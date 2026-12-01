// dumper.mm — 在 __DATA 段内扫描 GUObjectArray 结构（不依赖任何硬编码偏移）
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach/mach.h>
#import <mach/mach_vm.h>
#include <string>
#include <vector>
#include <unordered_map>
#include <algorithm>

static uintptr_t g_base = 0;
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


// ---- 回退: chunk 表被加密/混淆时, 直接在内存里找 FUObjectItem 数组 ----
// 特征: 连续 item (stride) 的 Object 指针指向的 UObject, 其 +0xC InternalIndex 依次递增
static bool itemIdx(uintptr_t itemAddr, uint32_t& idx) {
    uintptr_t o = 0;
    if (!rd(itemAddr, o) || !isHeap(o)) return false;
    uint8_t b[0x20];
    if (!sr(o, b, sizeof b)) return false;
    uintptr_t cls = *(uintptr_t*)(b + 0x10);
    if (!isHeap(cls) && !(cls > 0x100000000ULL && (cls >> 48) == 0)) return false;
    idx = *(uint32_t*)(b + 0xC);
    return true;
}
static bool looksLikeChunk(uintptr_t a, uint64_t stride, uint32_t base) {
    for (uint32_t k = 0; k < 6; k++) {
        uint32_t idx;
        if (!itemIdx(a + (uintptr_t)k * stride, idx) || idx != base + k) return false;
    }
    return true;
}
static std::vector<uintptr_t> scanChunks(uint32_t nChunks, uint64_t stride) {
    std::vector<uintptr_t> res(nChunks, 0);
    uint32_t found = 0;
    mach_vm_address_t addr = 0;
    while (found < nChunks) {
        mach_vm_size_t size = 0; vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64; mach_port_t obj;
        if (mach_vm_region(mach_task_self(), &addr, &size, VM_REGION_BASIC_INFO_64,
                           (vm_region_info_t)&info, &cnt, &obj) != KERN_SUCCESS) break;
        bool ok = (info.protection & VM_PROT_READ) && (info.protection & VM_PROT_WRITE);
        if (ok && size >= 0x10000 && size <= (mach_vm_size_t)0x40000000) {
            std::vector<uint8_t> buf;
            for (mach_vm_size_t off = 0; off < size; off += (4u << 20)) {
                size_t n = (size_t)std::min<mach_vm_size_t>(4u << 20, size - off);
                buf.assign(n, 0);
                vm_size_t got = 0;
                if (vm_read_overwrite(mach_task_self(), (vm_address_t)(addr + off), n,
                                      (vm_address_t)buf.data(), &got) != KERN_SUCCESS) continue;
                for (size_t i = 0; i + stride * 2 <= n; i += 8) {
                    uintptr_t o = *(uintptr_t*)(buf.data() + i);
                    if (!isHeap(o)) continue;
                    uintptr_t o2 = *(uintptr_t*)(buf.data() + i + stride);
                    if (!isHeap(o2)) continue;
                    uint32_t idx;
                    if (!itemIdx((uintptr_t)(addr + off + i), idx)) continue;
                    if (idx % 0x10000 != 0 || idx / 0x10000 >= nChunks) continue;
                    uint32_t ci = idx / 0x10000;
                    if (res[ci]) continue;
                    if (!looksLikeChunk((uintptr_t)(addr + off + i), stride, idx)) continue;
                    res[ci] = (uintptr_t)(addr + off + i);
                    found++;
                    L(@"fallback chunk[%u] = %p (stride 0x%llx)", ci, (void*)res[ci], (unsigned long long)stride);
                    if (found >= nChunks) break;
                }
                if (found >= nChunks) break;
            }
        }
        addr += size;
    }
    return res;
}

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

        // ---- 调试: chunk0 和前 4 个 item 的原始字节 ----
        {
            uint8_t sb[0x38] = {0}; NSMutableString* hx = [NSMutableString string];
            if (sr(bP, sb, sizeof sb)) { for (int j = 0; j < 0x38; j++) [hx appendFormat:@"%02x ", sb[j]]; L(@"struct @%p: %@", (void*)bP, hx); }
            uint8_t tb[0x20] = {0}; hx = [NSMutableString string];
            if (sr(bObjs, tb, sizeof tb)) { for (int j = 0; j < 0x20; j++) [hx appendFormat:@"%02x ", tb[j]]; L(@"chunk table @%p: %@", (void*)bObjs, hx); }
        }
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
        std::vector<uintptr_t> chunks(bNc, 0);
        {
            bool normal = true;
            for (uint32_t c = 0; c < bNc; c++) {
                uintptr_t ch = 0;
                if (!rd(bObjs + (uintptr_t)c * 8, ch) || !isHeap(ch)) { normal = false; break; }
                chunks[c] = ch;
            }
            if (!normal) {
                L(@"!! chunk 指针无效(疑似加密) -> 启用内存扫描回退");
                chunks = scanChunks(bNc, 0x18);
                bool any = false; for (auto c : chunks) if (c) any = true;
                if (!any) { L(@"fallback stride 0x18 无结果, 试 0x10"); chunks = scanChunks(bNc, 0x10); stride = 0x10; }
                else stride = 0x18;
            }
        }
        L(@"---- OBJECTS ----");
        for (uint32_t i = 0; i < bNm; i++) {
            uint32_t ci = i >> 16, ii = i & 0xFFFF;
            if ((int32_t)ci >= (int32_t)bNc) break;
            uintptr_t chunk = chunks[ci];
            if (!chunk) continue;
            uintptr_t o = 0;
            if (!rd(chunk + (uintptr_t)ii * stride, o) || !o) continue;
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
