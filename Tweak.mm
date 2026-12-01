// dumper.mm — 在 __DATA 段内扫描 GUObjectArray 结构（不依赖任何硬编码偏移）
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach/mach.h>
#include <string>
#include <vector>
#include <unordered_map>
#include <algorithm>

static uintptr_t g_base = 0;
static uint64_t  g_ptrKey = 0;
static FILE* g_fp = NULL;
static NSMutableString* g_out = nil;

static void L(NSString* fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString* s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    if (g_fp) { fprintf(g_fp, "%s\n", s.UTF8String); fflush(g_fp); }
    if (g_out) { [g_out appendString:s]; [g_out appendString:@"\n"]; }
}

static inline bool sr(uintptr_t a, void* d, size_t n) {
    if (!a || a < 0x100000000ULL || (a >> 48) != 0) return false;
    vm_size_t got = 0;
    return vm_read_overwrite(mach_task_self(), (vm_address_t)a, (vm_size_t)n,
                             (vm_address_t)d, &got) == KERN_SUCCESS && got == (vm_size_t)n;
}
template <class T> static inline bool rd(uintptr_t a, T& v) { return sr(a, &v, sizeof(T)); }
static inline bool isHeap(uintptr_t v) { return v > 0x100000000ULL && (v >> 48) == 0 && (v & 7) == 0; }

static void runDump(void) {
    @autoreleasepool {
        g_base = (uintptr_t)_dyld_get_image_header(0);
        const struct mach_header_64* mh = (const struct mach_header_64*)_dyld_get_image_header(0);
        intptr_t slide = _dyld_get_image_vmaddr_slide(0);
        L(@"=== SCAN DUMP  base=%p ===", (void*)g_base);

        uintptr_t dStart = 0, dEnd = 0;
        const uint8_t* p = (const uint8_t*)(mh + 1);
        for (uint32_t i = 0; i < mh->ncmds; i++) {
            const struct load_command* lc = (const struct load_command*)p;
            if (lc->cmd == LC_SEGMENT_64) {
                const struct segment_command_64* sg = (const struct segment_command_64*)lc;
                if (strncmp(sg->segname, "__DATA", 6) == 0 && strcmp(sg->segname, "__DATA_CONST") != 0
                    && strcmp(sg->segname, "__DATA_DIRTY") != 0) {
                    dStart = (uintptr_t)(sg->vmaddr + slide);
                    dEnd = dStart + (uintptr_t)sg->vmsize;
                }
            }
            p += lc->cmdsize;
        }
        L(@"__DATA %p - %p  (%.1f MB)", (void*)dStart, (void*)dEnd,
          (double)(dEnd - dStart) / 1048576.0);
        if (!dStart || dEnd <= dStart) { L(@"!! no __DATA"); return; }

        size_t sz = (size_t)(dEnd - dStart);
        std::vector<uint8_t> buf(sz, 0);
        for (size_t off = 0; off < sz; ) {
            size_t chunk = std::min<size_t>(1u << 20, sz - off);
            vm_size_t got = 0;
            if (vm_read_overwrite(mach_task_self(), (vm_address_t)(dStart + off),
                                  (vm_size_t)chunk, (vm_address_t)(buf.data() + off),
                                  &got) != KERN_SUCCESS) {
                L(@"read fail @+0x%zx", off);
                break;
            }
            off += chunk;
        }

        std::string best;
        uintptr_t bP = 0, bObjs = 0;
        uint32_t bMx = 0, bNm = 0, bMc = 0, bNc = 0;
        int hits = 0;
        for (size_t off = 0; off + 0x38 <= sz; off += 8) {
            uintptr_t objs = *(uintptr_t*)(buf.data() + off + 0x10);
            if (!isHeap(objs)) continue;
            uint32_t mx = *(uint32_t*)(buf.data() + off + 0x20);
            uint32_t nm = *(uint32_t*)(buf.data() + off + 0x24);
            uint32_t mc = *(uint32_t*)(buf.data() + off + 0x28);
            uint32_t nc = *(uint32_t*)(buf.data() + off + 0x2C);
            if (nm < 5000 || nm > 4000000) continue;
            if (mx < nm || mx > 4000000) continue;
            if (mx % 0x10000) continue;
            if (mc != mx / 0x10000) continue;
            if (nc != (nm + 0xFFFF) / 0x10000) continue;
            hits++;
            L(@"HIT __DATA+0x%zx  Objs=%p Max=%u Num=%u MaxCh=%u NumCh=%u",
              off, (void*)objs, mx, nm, mc, nc);
            if (!bP) { bP = dStart + off; bObjs = objs; bMx = mx; bNm = nm; bMc = mc; bNc = nc; }
        }
        L(@"candidates = %d", hits);
        if (!bP) { L(@"!! GUObjectArray not found"); return; }

        // ---- 破解 chunk 指针加密 ----
        {
            uint64_t k1 = 0, k2 = 0;
            bool okK = rd(g_base + 0x62aeee8ULL, k1) && rd(g_base + 0x62aeee0ULL, k2);
            L(@"PTR-KEY (0x62aeee8/0x62aeee0): k1=0x%llx k2=0x%llx  (%@)",
              (unsigned long long)k1, (unsigned long long)k2, okK ? @"read ok" : @"read fail");
            uint64_t enc = 0;
            if (rd(bObjs, enc)) {
                L(@"encrypted chunk0 = 0x%llx", (unsigned long long)enc);
                uint64_t ks[8] = {k1, k2, k1 ^ k2, ~k1, ~k2, ~(k1 ^ k2),
                                  (uint64_t)bObjs, (uint64_t)(bObjs >> 1)};
                const char* names[8] = {"k1","k2","k1^k2","~k1","~k2","~(k1^k2)","ObjAddr","Obj>>1"};
                for (int i = 0; i < 8; i++) {
                    if (!ks[i]) continue;
                    uintptr_t r = enc ^ ks[i];
                    if (isHeap(r)) { L(@"   DECRYPT %s -> chunk0=%p", names[i], (void*)r);
                                     if (!g_ptrKey) g_ptrKey = ks[i]; }
                }
                // 也试把 enc 当成 (chunk0 ^ key) 但 key 未知: 扫描 __DATA 里的 8 字节 key 候选
                // 约束: 解密结果必须落在 0x114000000..0x120000000 且 8 字节对齐
                uintptr_t ds = 0, de = 0;
                {
                    const struct mach_header_64* m0 = (const struct mach_header_64*)_dyld_get_image_header(0);
                    intptr_t sl3 = _dyld_get_image_vmaddr_slide(0);
                    const uint8_t* q = (const uint8_t*)(m0 + 1);
                    for (uint32_t i = 0; i < m0->ncmds; i++) {
                        const struct load_command* lc = (const struct load_command*)q;
                        if (lc->cmd == LC_SEGMENT_64) {
                            const struct segment_command_64* sg = (const struct segment_command_64*)lc;
                            if (!strcmp(sg->segname, "__DATA")) {
                                ds = (uintptr_t)(sg->vmaddr + sl3);
                                de = ds + (uintptr_t)sg->vmsize;
                            }
                        }
                        q += lc->cmdsize;
                    }
                }
                if (ds) {
                    std::vector<uint8_t> db((size_t)(de - ds), 0);
                    size_t got2 = 0;
                    for (size_t o2 = 0; o2 < db.size(); ) {
                        size_t ch = std::min<size_t>(1u << 20, db.size() - o2);
                        vm_size_t g3 = 0;
                        if (vm_read_overwrite(mach_task_self(), (vm_address_t)(ds + o2),
                                              (vm_size_t)ch, (vm_address_t)(db.data() + o2),
                                              &g3) != KERN_SUCCESS) break;
                        o2 += ch; got2 = o2;
                    }
                    int found = 0;
                    for (size_t o2 = 0; o2 + 8 <= got2 && found < 6; o2 += 8) {
                        uint64_t kk = *(uint64_t*)(db.data() + o2);
                        uintptr_t r = enc ^ kk;
                        if (r >= 0x110000000ULL && r < 0x120000000ULL && (r & 7) == 0) {
                            L(@"   KEY-SCAN hit: __DATA+0x%zx k=0x%llx -> chunk0=%p",
                              o2, (unsigned long long)kk, (void*)r);
                            found++;
                        }
                    }
                    L(@"   key-scan done, found=%d", found);
                }
            }
        }

        // ---- 调试: chunk0 和前 4 个 item 的原始字节 ----
        uintptr_t c0 = 0;
        if (!rd(bObjs, c0)) L(@"!! ObjObjects 不可读");
        else {
            L(@"chunk0 = %p", (void*)c0);
            for (int k = 0; k < 4; k++) {
                uint8_t raw[0x30] = {0};
                if (!sr(c0 + (uintptr_t)k * 0x18, raw, sizeof raw)) {
                    L(@"  item%d (stride 0x18) 不可读", k);
                    continue;
                }
                NSMutableString* hx = [NSMutableString string];
                for (int j = 0; j < 0x18; j++) [hx appendFormat:@"%02x ", raw[j]];
                L(@"  item%d @%p : %@", k, (void*)(c0 + (uintptr_t)k * 0x18), hx);
            }
            for (int k = 0; k < 4; k++) {
                uintptr_t o = 0;
                if (!rd(c0 + (uintptr_t)k * 0x10, o) || !o) continue;
                uint8_t b2[0x28] = {0};
                if (!sr(o, b2, sizeof b2)) continue;
                NSMutableString* hx = [NSMutableString string];
                for (int j = 0; j < 0x28; j++) [hx appendFormat:@"%02x ", b2[j]];
                L(@"  [stride0x10] obj%d = %p : %@", k, (void*)o, hx);
            }
        }

        // 枚举对象
        std::unordered_map<uintptr_t, int> hist;
        std::unordered_map<uintptr_t, uintptr_t> sample;
        int n = 0;
        // 自动判定 stride: 哪个能让 item 的第一个 qword 落在 image 范围内
        uint64_t stride = 0x18;
        {
            uintptr_t c0t = 0;
            if (rd(bObjs, c0t) && c0t) {
                const struct mach_header_64* m0 = (const struct mach_header_64*)_dyld_get_image_header(0);
                intptr_t sl2 = _dyld_get_image_vmaddr_slide(0);
                uintptr_t lo = (uintptr_t)(m0->flags ? 0 : 0), hi = 0;
                lo = (uintptr_t)(0x100000000ULL + (uintptr_t)sl2);
                hi = lo + 0x20000000ULL;   // 宽松: image 最多 512MB
                int g18 = 0, g10 = 0;
                for (int k = 0; k < 8; k++) {
                    uintptr_t a = 0, b2 = 0;
                    if (rd(c0t + (uintptr_t)k * 0x18, a) && a && a >= lo && a < hi) g18++;
                    if (rd(c0t + (uintptr_t)k * 0x10, b2) && b2 && b2 >= lo && b2 < hi) g10++;
                }
                if (g18 < g10) stride = 0x10;
                L(@"stride 判定: g18=%d g10=%d -> 用 0x%llx", g18, g10, (unsigned long long)stride);
            }
        }
        L(@"---- OBJECTS ----");
        for (uint32_t i = 0; i < bNm; i++) {
            uint32_t ci = i >> 16, ii = i & 0xFFFF;
            if ((int32_t)ci >= (int32_t)bNc) break;
            uintptr_t chunkEnc = 0;
            if (!rd(bObjs + (uintptr_t)ci * 8, chunkEnc) || !chunkEnc) continue;
            uintptr_t chunk = chunkEnc ^ (uintptr_t)g_ptrKey;
            if (!isHeap(chunk)) chunk = chunkEnc;              // 万一没加密
            uintptr_t oEnc = 0;
            if (!rd(chunk + (uintptr_t)ii * stride, oEnc) || !oEnc) continue;
            uintptr_t o = oEnc ^ (uintptr_t)g_ptrKey;
            if (!isHeap(o)) o = oEnc;                          // 万一没加密
            if (!isHeap(o)) continue;
            uint8_t b[0x28];
            if (!sr(o, b, sizeof b)) continue;
            uintptr_t cls = *(uintptr_t*)(b + 0x10);
            uint32_t  ni  = *(uint32_t*)(b + 0x18);
            uintptr_t out = *(uintptr_t*)(b + 0x20);
            n++;
            hist[cls]++;
            if (!sample.count(cls)) sample[cls] = o;
            if (n <= 2000)
                L(@"[%06u] %p  cls=%p  ni=0x%x  outer=%p", i, (void*)o, (void*)cls, ni, (void*)out);
        }
        L(@"objects = %d, classes = %zu", n, (size_t)hist.size());

        std::vector<std::pair<uintptr_t,int>> v(hist.begin(), hist.end());
        std::sort(v.begin(), v.end(), [](auto& a, auto& b){ return a.second > b.second; });
        L(@"---- CLASS HISTOGRAM ----");
        for (size_t i = 0; i < v.size() && i < 120; i++)
            L(@"  cls=%p  count=%d  sample=%p", (void*)v[i].first, v[i].second, (void*)sample[v[i].first]);
        L(@"=== DONE ===");
    }
}

static UIWindow* keyWin(void) {
    for (UIScene* sc in UIApplication.sharedApplication.connectedScenes)
        if ([sc isKindOfClass:UIWindowScene.class])
            for (UIWindow* w in ((UIWindowScene*)sc).windows)
                if (w.isKeyWindow) return w;
    return UIApplication.sharedApplication.windows.firstObject;
}

static void showPanel(NSString* text) {
    UIWindow* w = keyWin();
    if (!w) return;
    UIViewController* vc = [UIViewController new];
    vc.view.backgroundColor = [UIColor blackColor];
    UITextView* tv = [[UITextView alloc] initWithFrame:vc.view.bounds];
    tv.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    tv.backgroundColor = [UIColor blackColor];
    tv.textColor = [UIColor colorWithRed:0.3 green:1 blue:0.4 alpha:1];
    tv.font = [UIFont fontWithName:@"Menlo" size:9];
    tv.editable = NO;
    tv.text = text;
    [vc.view addSubview:tv];
    vc.modalPresentationStyle = UIModalPresentationFullScreen;
    [w.rootViewController presentViewController:vc animated:YES completion:nil];
}

__attribute__((constructor))
static void entry(void) {
    @autoreleasepool {
        g_out = [NSMutableString new];
        NSString* doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,
                                                            NSUserDomainMask, YES).firstObject;
        NSString* path = [doc stringByAppendingPathComponent:@"ue_dump.txt"];
        g_fp = fopen(path.UTF8String, "w");
        L(@"loaded -> %@", path);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(35 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            runDump();
            if (g_fp) { fclose(g_fp); g_fp = NULL; }
            NSString* head = [g_out length] > 30000 ? [g_out substringToIndex:30000] : g_out;
            showPanel(head);
        });
    }
}
