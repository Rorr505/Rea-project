// dumper.mm — UE5 iOS GNames / GUObjectArray 定位 + 全量 dump  (v2: 悬浮菜单 + 导出到“文件”App)
// 编译: GitHub Actions (macos-14, 真 iPhoneOS SDK), 需要 -std=gnu++17 -fobjc-arc
//   clang++ -arch arm64 -isysroot $(xcrun --sdk iphoneos --show-sdk-path) -miphoneos-version-min=13.0 \
//           -std=gnu++17 -fobjc-arc -dynamiclib -framework Foundation -framework UIKit \
//           -framework QuartzCore dumper.mm -o dumper.dylib
// 注入: Feather / 轻松签+ / ESign → dylib 必须放成 Evolution.app/dumper.dylib
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach/mach.h>
#include <cstdint>
#include <cstring>
#include <cstdarg>
#include <cstdio>
#include <string>
#include <vector>
#include <unordered_map>
#include <algorithm>
#include <atomic>

static uintptr_t g_base = 0;
static std::vector<std::pair<uintptr_t, uintptr_t>> g_segs;
static uintptr_t g_pool = 0, g_objs = 0, g_uarr = 0;
static uint64_t  g_stride = 0x18;
static uintptr_t g_blocks[8192];
static uint32_t  g_numEl = 0, g_numCh = 0, g_maxEl = 0;
static int       g_poolOK = 0, g_objsOK = 0, g_objN = 0, g_clsN = 0;
static uint32_t  g_metaNi = 0;           // "Class" 元类对象的 FName ComparisonIndex (不依赖名字池)
static uintptr_t g_hdrOff = 0;           // FNameEntry 里 header 之前的字节数 (0 或 4: ComparisonId)
static uintptr_t g_imgLo = 0, g_imgHi = 0;
static bool      g_verboseSegs = true;

// ---- 输出 / UI 共享状态 (dump 线程写, UI 线程读) ----
static NSString*  g_dir  = nil;          // Documents 目录
static NSString*  g_path = nil;          // ue_dump.txt (完整日志)
static FILE*      g_fp = NULL;           // 完整日志
static FILE*      g_secFp = NULL;        // 当前分节文件 (objects / classes / offsets / raw)
static NSObject*  g_lock = nil;
static NSMutableArray<NSString*>* g_tail = nil;   // 最近日志 (给菜单显示)
static unsigned   g_tailVer = 0;
static unsigned   g_secCnt = 0;
static NSString*  g_status = @"Idle";
static volatile double g_prog = 0;
static volatile int    g_state = 0;      // 0 idle / 1 running / 2 done / 3 incomplete
static std::atomic<bool> g_running(false);

static void L(NSString* fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString* s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    bool toNSLog = false;
    @synchronized (g_lock) {
        const char* u = s.UTF8String;
        if (g_fp)    { fputs(u, g_fp);    fputc('\n', g_fp); }
        if (g_secFp) { fputs(u, g_secFp); fputc('\n', g_secFp); }
        bool keep = (g_secFp == NULL) || ((g_secCnt++ % 400) == 0);   // 分节里的海量行只抽样显示
        if (keep && g_tail) {
            [g_tail addObject:s];
            if (g_tail.count > 200) [g_tail removeObjectsInRange:NSMakeRange(0, g_tail.count - 200)];
            g_tailVer++;
        }
        toNSLog = (g_secFp == NULL);
    }
    if (toNSLog) NSLog(@"[UED] %@", s);
}

static NSString* pathFor(NSString* name) { return [g_dir stringByAppendingPathComponent:name]; }

static void secBegin(NSString* name) {
    @synchronized (g_lock) {
        if (g_secFp) { fclose(g_secFp); g_secFp = NULL; }
        g_secFp = fopen(pathFor(name).UTF8String, "w");
        g_secCnt = 0;
    }
}
static void secEnd(void) {
    @synchronized (g_lock) { if (g_secFp) { fclose(g_secFp); g_secFp = NULL; } }
}
static void setStatus(NSString* s, double p) {
    @synchronized (g_lock) { g_status = [s copy]; if (p >= 0) g_prog = p; }
}
// ---------------------------------------------------------------- 安全读
static inline bool sr(uintptr_t a, void* d, size_t n) {
    if (!a || a < 0x100000000ULL || (a >> 48) != 0) return false;
    vm_size_t got = 0;
    kern_return_t kr = vm_read_overwrite(mach_task_self(), (vm_address_t)a,
                                         (vm_size_t)n, (vm_address_t)d, &got);
    return kr == KERN_SUCCESS && got == (vm_size_t)n;
}
template <class T> static inline bool rd(uintptr_t a, T& v) { return sr(a, &v, sizeof(T)); }

static bool ptrOk(uintptr_t a) {
    uint32_t t = 0;
    if (!a || a < 0x100000000ULL || (a >> 48) != 0 || (a & 7)) return false;
    return sr(a, &t, 4);
}

// ---------------------------------------------------------------- 段
static void addImageSegs(const struct mach_header_64* mh, intptr_t slide, const char* path) {
    const uint8_t* p = (const uint8_t*)(mh + 1);
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command* lc = (const struct load_command*)p;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64* sg = (const struct segment_command_64*)lc;
            char nm[17] = {0};
            memcpy(nm, sg->segname, 16);
            bool skip = !strcmp(nm, "__TEXT") || !strcmp(nm, "__PAGEZERO") ||
                        !strcmp(nm, "__LINKEDIT");
            bool isData = !strncmp(nm, "__DATA", 6);
            bool writable = (sg->initprot & VM_PROT_WRITE) != 0;
            if (!skip && (isData || writable) && sg->vmsize) {
                uintptr_t s = (uintptr_t)(sg->vmaddr + slide);
                g_segs.push_back({s, s + (uintptr_t)sg->vmsize});
                if (g_verboseSegs)
                    L(@"  seg %s %p +0x%llx  [%s]", nm, (void*)s,
                      (unsigned long long)sg->vmsize, path);
            }
        }
        p += lc->cmdsize;
    }
}

static void collectSegs(void) {
    g_segs.clear();
    NSString* bp = NSBundle.mainBundle.bundlePath;
    const char* bundle = bp ? bp.UTF8String : NULL;
    uint32_t n = _dyld_image_count();
    if (g_verboseSegs) L(@"images=%u bundle=%s", n, bundle ? bundle : "(nil)");

    for (int pass = 0; pass < 2 && g_segs.empty(); pass++) {
        for (uint32_t i = 0; i < n; i++) {
            const char* path = _dyld_get_image_name(i);
            const struct mach_header* h = _dyld_get_image_header(i);
            if (!path || !h || h->magic != MH_MAGIC_64) continue;
            if (i == 0 && !g_base) {
                g_base = (uintptr_t)h;
                const struct mach_header_64* m0 = (const struct mach_header_64*)h;
                intptr_t sl = _dyld_get_image_vmaddr_slide(0);
                const uint8_t* q = (const uint8_t*)(m0 + 1);
                g_imgLo = (uintptr_t)-1; g_imgHi = 0;
                for (uint32_t k = 0; k < m0->ncmds; k++) {
                    const struct load_command* lc = (const struct load_command*)q;
                    if (lc->cmd == LC_SEGMENT_64) {
                        const struct segment_command_64* sg = (const struct segment_command_64*)lc;
                        if (strncmp(sg->segname, "__PAGEZERO", 10) != 0 && sg->vmsize) {
                            uintptr_t lo = (uintptr_t)(sg->vmaddr + sl);
                            uintptr_t hi = lo + (uintptr_t)sg->vmsize;
                            if (lo < g_imgLo) g_imgLo = lo;
                            if (hi > g_imgHi) g_imgHi = hi;
                        }
                    }
                    q += lc->cmdsize;
                }
            }
            if (strstr(path, "dumper")) continue;               // 跳过自己
            bool inApp = bundle && strstr(path, bundle) != NULL;
            bool sys = !strncmp(path, "/usr/lib", 8) || !strncmp(path, "/System", 7) ||
                       !strncmp(path, "/Library", 8) || !strncmp(path, "/private/preboot", 16);
            // pass 0: 只扫 app 包内的镜像 (主程序 + Frameworks)
            // pass 1: 兜底, 扫所有非系统镜像
            if (pass == 0 && !inApp) continue;
            if (pass == 1 && sys) continue;
            if (g_verboseSegs) L(@"image[%u] %p %s", i, (void*)h, path);
            addImageSegs((const struct mach_header_64*)h,
                         _dyld_get_image_vmaddr_slide(i), path);
        }
    }
    g_verboseSegs = false;
}

// ---------------------------------------------------------------- FName
struct FNameHdr { uint16_t bIsWide : 1, ProbeHash : 5, Len : 10; };

static void cacheBlocks(uintptr_t blocksAddr) {
    memset(g_blocks, 0, sizeof g_blocks);
    for (int i = 0; i < 8192; i++) {
        uintptr_t b = 0;
        if (!rd(blocksAddr + (uintptr_t)i * 8, b)) break;
        if (!b) break;
        g_blocks[i] = b;
    }
}

static std::string fname(uint32_t id) {
    uint32_t blk = id >> 16, off = id & 0xFFFF;
    if (blk >= 8192 || !g_blocks[blk]) return std::string();
    uintptr_t e = g_blocks[blk] + (uintptr_t)off * 2 + g_hdrOff;
    uint16_t raw = 0;
    if (!rd(e, raw)) return std::string();
    FNameHdr h; memcpy(&h, &raw, 2);
    if (h.Len == 0 || h.Len > 1000) return std::string();
    if (h.bIsWide) {
        uint16_t w[1024];
        if (!sr(e + 2, w, h.Len * 2)) return std::string();
        std::string s;
        for (int i = 0; i < h.Len; i++) s.push_back((char)(w[i] & 0x7F));
        return s;
    }
    char c[1024];
    if (!sr(e + 2, c, h.Len)) return std::string();
    return std::string(c, h.Len);
}

// FNameEntryAllocator = { FRWLock Lock(大小随平台变化); u32 CurrentBlock; u32 CurrentByteCursor; u8* Blocks[8192]; }
// 不假设 Lock 的大小: 直接找 Blocks[0] (指向 "None" 条目), 再看它前面 8 字节的 CurrentBlock/Cursor.
static void logHex(uintptr_t a, size_t before, size_t after);   // fwd decl

static bool isNoneEntry(uintptr_t b0, uintptr_t ho) {
    if (!b0) return false;
    char nm[5] = {0};
    // 优先: header + "None"（排除 "LSE_None" 这种字符串表）
    uint16_t raw = 0;
    if (rd(b0 + ho, raw)) {
        int wide = raw & 1;
        int len  = (raw >> 6) & 0x3FF;
        if (!wide && len == 4 && sr(b0 + ho + 2, nm, 4) && memcmp(nm, "None", 4) == 0)
            return true;
    }
    // 回退: 只要 "None" 出现在 header 之后，交给 validateBlock0 判定
    memset(nm, 0, sizeof nm);
    return sr(b0 + ho + 2, nm, 4) && memcmp(nm, "None", 4) == 0;
}

// 强验证: block0 里连续 10 个 entry 都必须是合法 ASCII FName，第 0 个必须是 "None"
static bool validateBlock0(uintptr_t b0, uintptr_t ho) {
    uintptr_t p = b0;
    for (int i = 0; i < 10; i++) {
        uint16_t raw = 0;
        if (!rd(p + ho, raw)) return false;
        int wide = raw & 1;
        int len  = (raw >> 6) & 0x3FF;
        if (wide || len < 1 || len > 96) return false;
        char buf[100];
        if (!sr(p + ho + 2, buf, len)) return false;
        for (int j = 0; j < len; j++) {
            unsigned char c = (unsigned char)buf[j];
            if (c < 0x20 || c > 0x7E) return false;
        }
        if (i == 0 && (len != 4 || memcmp(buf, "None", 4) != 0)) return false;
        uintptr_t step = (uintptr_t)ho + 2 + (uintptr_t)len;
        if (step & 1) step++;
        p += step;
    }
    return true;
}

// 校验: p 是 Blocks[] 数组地址 (前面 8 字节是 CurrentBlock / CurrentByteCursor)
static bool acceptBlocks(uintptr_t p, bool verbose) {
    uint32_t cb = 0, cc = 0;
    if (!rd(p - 8, cb) || !rd(p - 4, cc)) return false;
    if (verbose) L(@"  ref @%p  CurrentBlock=%u Cursor=0x%x", (void*)p, cb, cc);
    if (cb > 8192 || cc > 0x40000) return false;   // FIX: cursor 可能正好落在块边界
    // FIX: 不再要求 Blocks[0..cb] 全部非空（UE 允许按需分配/空洞）
    uintptr_t b0 = 0, b1 = 0;
    if (!rd(p, b0) || !ptrOk(b0)) return false;
    if (cb >= 1 && (!rd(p + 8, b1) || !ptrOk(b1))) return false;
    cacheBlocks(p);
    if (fname(0) != "None") {
        // 名字池布局可能不同 -> 用连续 entry 结构再判一次，不通过就继续找下一个
        if (!validateBlock0(b0, g_hdrOff)) {
            static int rej = 0;
            if (rej++ < 20)
                L(@"reject candidate @%p cb=%u cc=0x%x (block0 不是合法 FName 表)", (void*)p, cb, cc);
            return false;
        }
        L(@"acceptBlocks: header 变体 @%p cb=%u cc=0x%x (validateBlock0 通过)", (void*)p, cb, cc);
    }
    g_pool = p;
    L(@"FNamePool: Blocks=%p CurrentBlock=%u Cursor=0x%x", (void*)p, cb, cc);
    return true;
}

struct Region { uintptr_t s, e; };
static bool findObjectsLoose(const std::vector<Region>& rs);   // fwd decl (定义在后面)

static std::vector<Region> rwRegions(void) {
    std::vector<Region> v;
    vm_address_t a = 0;
    for (;;) {
        vm_size_t sz = 0;
        vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t obj = MACH_PORT_NULL;
        if (vm_region_64(mach_task_self(), &a, &sz, VM_REGION_BASIC_INFO_64,
                         (vm_region_info_t)&info, &cnt, &obj) != KERN_SUCCESS) break;
        if ((info.protection & (VM_PROT_READ | VM_PROT_WRITE)) == (VM_PROT_READ | VM_PROT_WRITE)
            && a >= 0x100000000ULL && sz)
            v.push_back({(uintptr_t)a, (uintptr_t)a + (uintptr_t)sz});
        a += sz;
        if (!a) break;
    }
    return v;
}

static void scanMem(const std::vector<Region>& rs, const void* pat, size_t n,
                    size_t align, std::vector<uintptr_t>& out, size_t maxHits) {
    const size_t CH = 1u << 20;
    std::vector<uint8_t> buf(CH + n);
    for (auto& r : rs) {
        for (uintptr_t a = r.s; a < r.e && out.size() < maxHits; a += CH) {
            size_t len = (size_t)std::min<uintptr_t>(CH + n, r.e - a);
            vm_size_t got = 0;
            if (vm_read_overwrite(mach_task_self(), (vm_address_t)a, (vm_size_t)len,
                                  (vm_address_t)buf.data(), &got) != KERN_SUCCESS || got < n)
                continue;
            size_t lim = std::min<size_t>(CH, (size_t)got - n + 1);
            const uint8_t* base = buf.data();
            size_t i = 0;
            while (i < lim) {
                const uint8_t* h = (const uint8_t*)memmem(base + i, lim + n - 1 - i, pat, n);
                if (!h) break;
                size_t off = (size_t)(h - base);
                if (off >= lim) break;
                uintptr_t ha = a + off;
                bool self = (ha >= (uintptr_t)pat && ha < (uintptr_t)pat + n) ||
                            (ha >= (uintptr_t)buf.data() && ha < (uintptr_t)buf.data() + buf.size());
                if (!self && (ha % align) == 0) out.push_back(ha);
                i = off + 1;
            }
        }
    }
}

static void logHex(uintptr_t a, size_t before, size_t after) {
    size_t n = before + after;
    std::vector<uint8_t> b(n);
    if (!sr(a - before, b.data(), n)) { L(@"    (unreadable %p)", (void*)a); return; }
    for (size_t r = 0; r < n; r += 16) {
        NSMutableString* hx = [NSMutableString string];
        for (size_t i = r; i < r + 16 && i < n; i++) [hx appendFormat:@"%02x ", b[i]];
        L(@"    %p %@", (void*)(a - before + r), hx);
    }
}

// needle 在代码里只存异或后的字节, 运行时解码, 避免日志/常量里出现原文被自己扫到
static std::string needle(int k) {
    static const uint8_t e0[] = { 0x63, 0x58, 0x55, 0x44, 0x71, 0x53, 0x4e, 0x51, 0x44, 0x53, 0x55, 0x58 };
    static const uint8_t e1[] = { 0x72, 0x55, 0x53, 0x54, 0x42, 0x55, 0x71, 0x53, 0x4e, 0x51, 0x44, 0x53, 0x55, 0x58 };
    static const uint8_t e2[] = { 0x0e, 0x72, 0x42, 0x53, 0x48, 0x51, 0x55, 0x0e, 0x64, 0x4f, 0x46, 0x48, 0x4f, 0x44 };
    static const uint8_t e3[] = { 0x71, 0x4d, 0x40, 0x58, 0x44, 0x53, 0x62, 0x4e, 0x4f, 0x55, 0x53, 0x4e, 0x4d, 0x4d, 0x44, 0x53 };
    const uint8_t* e[4] = { e0, e1, e2, e3 };
    const size_t   n[4] = { sizeof e0, sizeof e1, sizeof e2, sizeof e3 };
    volatile uint8_t key = 0x21;
    std::string r(n[k], 0);
    for (size_t i = 0; i < n[k]; i++) r[i] = (char)(e[k][i] ^ key);
    return r;
}

__attribute__((unused)) static void probeNames(const std::vector<Region>& rs) {
    static bool done = false;
    if (done) return;
    done = true;
    for (int k = 0; k < 4; k++) {
        std::string nd = needle(k);
        std::string wd;
        for (char c : nd) { wd.push_back(c); wd.push_back(0); }
        std::vector<uintptr_t> ha, hw;
        scanMem(rs, nd.data(), nd.size(), 1, ha, 200);
        scanMem(rs, wd.data(), wd.size(), 2, hw, 200);
        L(@"probe[%d] len=%zu  ascii=%zu  utf16=%zu", k, nd.size(), ha.size(), hw.size());
        int shown = 0;
        for (uintptr_t h : ha) if (shown++ < 3) { L(@"  ascii hit %p", (void*)h); logHex(h, 0x20, 0x30); }
        shown = 0;
        for (uintptr_t h : hw) if (shown++ < 2) { L(@"  utf16 hit %p", (void*)h); logHex(h, 0x20, 0x30); }
    }
}

// 兜底: 在内存里找 "None"+第二个 entry 的第一个 block (兼容 entry 前面带 4 字节 ComparisonId 的布局),
// 再找谁指向它
// 结构特征扫描 (不依赖任何字符串, 名字被加密/混淆时也能定位 Blocks[]):
//   [u32 CurrentBlock=cb][u32 CurrentByteCursor=cc][ptr Blocks[0..cb] 全非空][Blocks[cb+1]==0]
static bool probeUObjArray(const std::vector<Region>& rs) {
    const size_t CH = 1u << 20;
    std::vector<uint8_t> buf(CH + 0x40);
    for (auto& r : rs) {
        for (uintptr_t a = r.s; a < r.e; a += CH) {
            size_t len = (size_t)std::min<uintptr_t>(CH + 0x40, r.e - a);
            vm_size_t got = 0;
            if (vm_read_overwrite(mach_task_self(), (vm_address_t)a, (vm_size_t)len,
                                  (vm_address_t)buf.data(), &got) != KERN_SUCCESS || got < 0x40)
                continue;
            size_t lim = std::min<size_t>(CH, (size_t)got - 0x30);
            for (size_t i = 0; i < lim; i += 8) {
                uint64_t objs; uint32_t mx, nm, mc, nc;
                memcpy(&objs, &buf[i + 0x10], 8);
                memcpy(&mx, &buf[i + 0x20], 4);
                memcpy(&nm, &buf[i + 0x24], 4);
                memcpy(&mc, &buf[i + 0x28], 4);
                memcpy(&nc, &buf[i + 0x2C], 4);
                if (objs < 0x100000000ULL || (objs >> 40)) continue;
                if (nm < 1000 || mx < nm || mc == 0 || nc == 0 || nc > mc) continue;
                // FIX: UE 里 MaxChunks = ceil(MaxElements/65536)，不是整除关系
                if ((uint64_t)mc * 0x10000 < (uint64_t)mx) continue;
                // FIX: NumChunks 只需覆盖 NumElements
                if ((uint64_t)nc * 0x10000 < (uint64_t)nm) continue;
                uintptr_t c0 = 0;
                if (!rd((uintptr_t)objs, c0) || !c0) continue;
                for (uint64_t st : {(uint64_t)0x18, (uint64_t)0x10}) {
                    int good = 0;
                    for (int k = 0; k < 32; k++) {
                        uintptr_t o = 0, c1 = 0, c2 = 0, c3 = 0;
                        if (rd(c0 + (uintptr_t)k * st, o) && o &&
                            rd(o + 0x10, c1) && c1 && rd(c1 + 0x10, c2) && c2 &&
                            rd(c2 + 0x10, c3) && c3 == c2) good++;
                    }
                    if (good < 16) continue;
                    uintptr_t p = a + i;
                    L(@"UOBJARRAY(name-free) @%p (base+0x%llx) Num=%u Max=%u Chunks=%u stride=0x%llx good=%d/32",
                      (void*)p, (unsigned long long)(p - g_base), nm, mx, nc,
                      (unsigned long long)st, good);
                    // 元类 "Class": ClassPrivate 指向自己
                    uint32_t lim2 = std::min<uint32_t>(nm, 300000);
                    int metas = 0;
                    for (uint32_t n = 0; n < lim2 && metas < 3; n++) {
                        uintptr_t ch = 0, o = 0, c1 = 0;
                        if (!rd((uintptr_t)objs + (uintptr_t)(n >> 16) * 8, ch) || !ch) continue;
                        if (!rd(ch + (uintptr_t)(n & 0xFFFF) * st, o) || !o) continue;
                        if (!rd(o + 0x10, c1) || c1 != o) continue;
                        uint32_t ni = 0, nn = 0;
                        rd(o + 0x18, ni); rd(o + 0x1C, nn);
                        L(@"  metaclass obj=%p idx=%u NameIndex=0x%x (blk %u off 0x%x) Number=%u",
                          (void*)o, n, ni, ni >> 16, ni & 0xFFFF, nn);
                        if (!g_metaNi) g_metaNi = ni;
                        metas++;
                    }
                    return true;
                }
            }
        }
    }
    L(@"UOBJARRAY(name-free): not found");
    return false;
}

// 常量 key 的 XOR / 加法混淆探测: 找和明文 needle 逐字节"差分相同"的串
static void invProbe(const std::vector<Region>& rs) {
    static bool done = false;
    if (done) return;
    done = true;
    std::string P = needle(0);
    const size_t n = P.size();
    const size_t CH = 1u << 20;
    std::vector<uint8_t> buf(CH + n);
    int shown = 0, total = 0;
    for (auto& r : rs) {
        for (uintptr_t a = r.s; a < r.e && shown < 12; a += CH) {
            size_t len = (size_t)std::min<uintptr_t>(CH + n, r.e - a);
            vm_size_t got = 0;
            if (vm_read_overwrite(mach_task_self(), (vm_address_t)a, (vm_size_t)len,
                                  (vm_address_t)buf.data(), &got) != KERN_SUCCESS || got < n)
                continue;
            size_t lim = std::min<size_t>(CH, (size_t)got - n + 1);
            for (size_t i = 0; i < lim; i++) {
                uintptr_t ha = a + i;
                if (ha >= (uintptr_t)buf.data() && ha < (uintptr_t)buf.data() + buf.size()) continue;
                const uint8_t* w = &buf[i];
                for (int mode = 0; mode < 2; mode++) {
                    uint8_t key = mode == 0 ? (uint8_t)(w[0] ^ (uint8_t)P[0])
                                            : (uint8_t)(w[0] - (uint8_t)P[0]);
                    if (key == 0) continue;
                    bool ok = true;
                    for (size_t j = 1; j < n && ok; j++) {
                        uint8_t exp = mode == 0 ? (uint8_t)((uint8_t)P[j] ^ key)
                                                : (uint8_t)((uint8_t)P[j] + key);
                        if (w[j] != exp) ok = false;
                    }
                    if (!ok) continue;
                    total++;
                    if (shown++ < 12) {
                        L(@"inv hit %p mode=%s key=0x%02x", (void*)ha, mode == 0 ? "xor" : "add", key);
                        logHex(ha, 0x10, 0x20);
                    }
                }
            }
        }
    }
    L(@"inv probe total=%d", total);
}

static int sigScan(const std::vector<Region>& rs, const char* tag) {
    const size_t CH = 1u << 20;
    std::vector<uint8_t> buf(CH + 16);
    int found = 0;
    for (auto& r : rs) {
        for (uintptr_t a = r.s; a < r.e && found < 10; a += CH) {
            size_t len = (size_t)std::min<uintptr_t>(CH + 16, r.e - a);
            vm_size_t got = 0;
            if (vm_read_overwrite(mach_task_self(), (vm_address_t)a, (vm_size_t)len,
                                  (vm_address_t)buf.data(), &got) != KERN_SUCCESS || got < 24)
                continue;
            size_t lim = std::min<size_t>(CH, (size_t)got - 8);
            for (size_t i = 8; i < lim; i += 8) {
                uintptr_t p = a + i;
                if (p & 7) continue;
                uint64_t b0; uint32_t cb, cc;
                memcpy(&b0, &buf[i], 8);
                memcpy(&cb, &buf[i - 8], 4);
                memcpy(&cc, &buf[i - 4], 4);
                if (b0 < 0x100000000ULL || (b0 >> 40) || (b0 & 3)) continue;
                if (cb < 8 || cb > 4000 || cc < 0x400 || cc > 0x20000 || (cc & 1)) continue;
                bool ok = true;
                for (uint32_t k = 0; k <= cb && ok; k++) {
                    uintptr_t bk = 0;
                    if (!rd(p + (uintptr_t)k * 8, bk) || bk < 0x100000000ULL || (bk >> 40) || (bk & 3))
                        ok = false;
                }
                uintptr_t nx = 1;
                if (!ok || !rd(p + (uintptr_t)(cb + 1) * 8, nx) || nx != 0) continue;
                found++;
                L(@"sig[%s] Blocks=%p (base+0x%llx) CurrentBlock=%u Cursor=0x%x",
                  tag, (void*)p, (unsigned long long)(p - g_base), cb, cc);
                if (g_metaNi && (g_metaNi >> 16) <= cb) {
                    uintptr_t bb = 0;
                    if (rd(p + (uintptr_t)(g_metaNi >> 16) * 8, bb) && bb) {
                        for (uintptr_t ho : {(uintptr_t)0, (uintptr_t)4}) {
                            uintptr_t e = bb + (uintptr_t)(g_metaNi & 0xFFFF) * 2 + ho;
                            uint16_t raw = 0; uint8_t ch[5] = {0};
                            if (!rd(e, raw)) continue;
                            FNameHdr hh; memcpy(&hh, &raw, 2);
                            if (hh.Len != 5 || hh.bIsWide || !sr(e + 2, ch, 5)) continue;
                            static const char K[5] = {'C','l','a','s','s'};
                            L(@"  META entry ho=%llu hdr=%04x chars=%02x %02x %02x %02x %02x  xor('Class')=%02x %02x %02x %02x %02x",
                              (unsigned long long)ho, raw, ch[0], ch[1], ch[2], ch[3], ch[4],
                              ch[0]^K[0], ch[1]^K[1], ch[2]^K[2], ch[3]^K[3], ch[4]^K[4]);
                            if (!memcmp(ch, K, 5) && !g_pool) {
                                g_hdrOff = ho; cacheBlocks(p); g_pool = p;
                                L(@"  ACCEPT pool Blocks=%p hdrOff=%llu", (void*)p, (unsigned long long)ho);
                            }
                        }
                    }
                }
                L(@"  block0 head:");
                logHex(b0, 0, 0x40);
                uintptr_t blast = 0;
                if (rd(p + (uintptr_t)cb * 8, blast)) {
                    L(@"  block[%u] head:", cb);
                    logHex(blast, 0, 0x20);
                }
                if (found >= 10) break;
            }
        }
    }
    return found;
}

static bool findPoolHeap(void) {
    std::vector<Region> rs = rwRegions();
    L(@"heap scan: %zu RW regions", rs.size());
    int n = sigScan(rs, "heap");
    L(@"sig[heap] candidates=%d", n);
    invProbe(rs);
    return g_pool != 0;
}

static bool findPool(bool heap) {
    int cand = 0;
    for (uintptr_t ho : {(uintptr_t)0, (uintptr_t)4}) {
        g_hdrOff = ho;
        const size_t CH = 1u << 20;          // 1MB 分块: 单次读 3MB+ 会 KERN_FAILURE
        for (auto& sg : g_segs) {
            size_t sz = (size_t)(sg.second - sg.first);
            if (sz < 24) continue;
            std::vector<uint8_t> buf(CH + 64);
            for (uintptr_t a = sg.first; a + 8 < sg.second; a += CH) {
                size_t want = (size_t)std::min<uintptr_t>(CH + 8, sg.second - a);
                vm_size_t got = 0;
                kern_return_t kr = vm_read_overwrite(mach_task_self(), (vm_address_t)a,
                                                     (vm_size_t)want,
                                                     (vm_address_t)buf.data(), &got);
                if (kr != KERN_SUCCESS || got < 16) {
                    static int logged = 0;
                    if (logged++ < 4)
                        L(@"  scan chunk FAIL @%p kr=%d got=%zu", (void*)a, (int)kr, (size_t)got);
                    continue;
                }
                size_t n = (size_t)got;
                for (size_t i = 8; i + 8 <= n; i += 8) {
                    uintptr_t b0 = 0;
                    memcpy(&b0, &buf[i], 8);
                    if (b0 < 0x100000000ULL || (b0 >> 48) || (b0 & 7)) continue;
                    if (!isNoneEntry(b0, ho)) continue;
                    cand++;
                    if (acceptBlocks(a + i, false)) return true;
                }
            }
        }
    }
    g_hdrOff = 0;
    L(@"findPool: data-seg 'None' pointer candidates=%d", cand);
    {
        std::vector<Region> dr;
        for (auto& sg : g_segs) dr.push_back({sg.first, sg.second});
        if (!g_metaNi) probeUObjArray(dr);
        int n = sigScan(dr, "data");
        L(@"sig[data] candidates=%d", n);
        if (g_pool) return true;
    }
    if (heap) return findPoolHeap();
    return false;
}

// ---------------------------------------------------------------- UObject
struct Obj {
    uintptr_t addr = 0, cls = 0, outer = 0;
    uint32_t  ni = 0; int32_t nn = 0;
    std::string name, cname;
};

static bool readObj(uintptr_t a, Obj& o) {
    uint8_t b[0x28];
    if (!sr(a, b, sizeof b)) return false;
    o.addr = a;
    o.cls   = *(uintptr_t*)(b + 0x10);
    o.ni    = *(uint32_t*)(b + 0x18);
    o.nn    = (int32_t)*(uint32_t*)(b + 0x1C);
    o.outer = *(uintptr_t*)(b + 0x20);
    if (!ptrOk(o.cls)) return false;
    o.name = fname(o.ni);
    return !o.name.empty();
}
static void clsName(Obj& o) {
    uint32_t i = 0;
    if (!rd(o.cls + 0x18, i)) { o.cname = "?"; return; }
    o.cname = fname(i);
    if (o.cname.empty()) o.cname = "?";
}

static bool probeArray(uintptr_t p) {
    uintptr_t objs = 0;
    uint32_t mx = 0, nm = 0, mc = 0, nc = 0;
    if (!rd(p + 0x10, objs) || !ptrOk(objs)) return false;
    if (!rd(p + 0x20, mx) || !rd(p + 0x24, nm)) return false;
    if (!rd(p + 0x28, mc) || !rd(p + 0x2C, nc)) return false;
    if (nm < 800 || mx < nm || nc < 1 || nc > 0x40 || mc < nc) return false;
    uintptr_t c0 = 0;
    if (!rd(objs, c0) || !ptrOk(c0)) return false;
    int good = 0;
    for (int i = 0; i < 32; i++) {
        uintptr_t o = 0; Obj t;
        if (rd(c0 + (uintptr_t)i * g_stride, o) && o && readObj(o, t)) good++;
    }
    if (good < 24) return false;
    g_uarr = p; g_objs = objs; g_maxEl = mx; g_numEl = nm; g_numCh = nc;
    return true;
}

static bool findArray(void) {
    uint64_t st[2] = {0x18, 0x10};
    for (int k = 0; k < 2; k++) {
        g_stride = st[k];
        for (auto& sg : g_segs)
            for (uintptr_t p = sg.first; p + 0x40 < sg.second; p += 8)
                if (probeArray(p)) return true;
    }
    return false;
}

static bool objAt(uint32_t i, Obj& o) {
    uint32_t ci = i >> 16, ii = i & 0xFFFF;
    if (!g_objs || ci >= g_numCh) return false;
    uintptr_t c = 0;
    if (!rd(g_objs + (uintptr_t)ci * 8, c) || !c) return false;
    uintptr_t a = 0;
    if (!rd(c + (uintptr_t)ii * g_stride, a) || !a) return false;
    return readObj(a, o);
}

// ---------------------------------------------------------------- 成员
static void dumpMembers(uintptr_t cls) {
    uintptr_t ch = 0;
    if (!rd(cls + 0x38, ch)) return;
    int guard = 0;
    while (ch && guard++ < 3000) {
        uintptr_t nx = 0; rd(ch + 0x28, nx);
        Obj f;
        if (!readObj(ch, f)) break;
        clsName(f);
        if (f.cname.find("Function") != std::string::npos)
            L(@"    UFUNCTION %s", f.name.c_str());
        else if (f.cname.find("Property") != std::string::npos)
            L(@"    UPROPERTY %s %s", f.cname.c_str(), f.name.c_str());
        ch = nx;
    }
}

// ---------------------------------------------------------------- dump
static void doDump(void) {
    L(@"==== UE5 iOS DUMP  base=%p  segs=%zu ====", (void*)g_base, g_segs.size());
    for (auto& s : g_segs)
        L(@"  %p - %p  (%.1f MB)", (void*)s.first, (void*)s.second,
          (double)(s.second - s.first) / 1048576.0);

    setStatus(@"Locating GNames…", 0.30);
    g_poolOK = (g_pool != 0) || findPool(true);
    L(@"GNames(Blocks[]) = %p  %@", (void*)g_pool, g_poolOK ? @"OK" : @"NOT FOUND");
    if (!g_poolOK) return;

    setStatus(@"Locating GUObjectArray…", 0.36);
    g_objsOK = findArray();
    if (!g_objsOK) {
        g_objsOK = findObjectsLoose(rwRegions());
        if (g_objsOK) L(@"GUObjectArray: vtable-verified fallback hit");
    }
    L(@"GUObjectArray = %p  ObjObjects=%p  Num=%u Max=%u Chunks=%u stride=0x%llx  %@",
      (void*)g_uarr, (void*)g_objs, g_numEl, g_maxEl, g_numCh, g_stride,
      g_objsOK ? @"OK" : @"NOT FOUND");
    if (!g_objsOK) return;

    setStatus(@"Dumping objects…", 0.40);
    secBegin(@"ue_objects.txt");
    L(@"---- OBJECTS ----");
    Obj o;
    for (uint32_t i = 0; i < g_numEl; i++) {
        if ((i & 0x7FF) == 0) g_prog = 0.40 + 0.25 * ((double)i / (double)g_numEl);
        if (!objAt(i, o)) continue;
        clsName(o);
        g_objN++;
        L(@"[%06u] %p  %-42s %s", i, (void*)o.addr,
          o.cname.c_str(), o.name.c_str());
    }
    L(@"objects = %d", g_objN);
    secEnd();

    setStatus(@"Dumping classes…", 0.65);
    secBegin(@"ue_classes.txt");
    L(@"---- CLASSES ----");
    for (uint32_t i = 0; i < g_numEl; i++) {
        if ((i & 0x7FF) == 0) g_prog = 0.65 + 0.30 * ((double)i / (double)g_numEl);
        if (!objAt(i, o)) continue;
        clsName(o);
        if (o.cname != "Class" && o.cname != "BlueprintGeneratedClass" &&
            o.cname != "WidgetBlueprintGeneratedClass") continue;
        g_clsN++;
        L(@"class %s {", o.name.c_str());
        dumpMembers(o.addr);
        L(@"}");
    }
    L(@"classes = %d", g_clsN);
    secEnd();

    secBegin(@"ue_offsets.txt");
    L(@"---- OFFSETS ----");
    L(@"UObject  vtable 0x00 flags 0x08 idx 0x0C class 0x10 name 0x18 outer 0x20 sz 0x28");
    L(@"UStruct  super 0x30 children 0x38 childProps 0x40 propsSize 0x48");
    L(@"FNamePool Blocks[] = base+0x%llx (curBlock = Blocks-8, cursor = Blocks-4)", (unsigned long long)(g_pool - g_base));
    L(@"FUObjectArray ObjObjects 0x10 ItemStride 0x%llx", g_stride);
    L(@"DONE");
    secEnd();
}



// =============================== 结构特征定位（不依赖 "None" 字符串） ===============================
static inline bool inImage(uintptr_t a) { return a >= g_imgLo && a < g_imgHi; }

// 一个 64KB 块的前 N 个 entry 是否都像合法 FNameEntry（Len 1..96 且纯可打印 ASCII）
static bool looksLikeNameBlock(uintptr_t blk, int cnt) {
    uintptr_t p = blk;
    int ones = 0, maxLen = 0;
    for (int i = 0; i < cnt; i++) {
        uint16_t raw = 0;
        if (!rd(p, raw)) return false;
        int wide = raw & 1;
        int len  = (raw >> 6) & 0x3FF;
        if (wide || len < 1 || len > 96) return false;
        char buf[100];
        if (!sr(p + 2, buf, len)) return false;
        for (int j = 0; j < len; j++) {
            unsigned char c = (unsigned char)buf[j];
            if (c < 0x20 || c > 0x7E) return false;
        }
        // UTF-16 常量 ("N\0e\0t\0") 会被解析成大量 Len==1 的单字符 entry -> 排除
        if (len == 1) ones++;
        if (len > maxLen) maxLen = len;
        uintptr_t step = 2 + (uintptr_t)len;
        if (step & 1) step++;
        p += step;
    }
    if (ones * 2 >= cnt) return false;   // 一半以上是单字符 = UTF-16 误判
    if (maxLen < 4) return false;        // 至少要有一个 Len>=4 的名字
    return true;
}


// arr 可能是 Blocks[i]（不是 [0]）：往前回溯找合法的 CurrentBlock/CurrentByteCursor
static bool huntPoolFrom(uintptr_t arr, const char* tag) {
    for (int back = 0; back <= 160; back++) {
        uintptr_t base = arr - (uintptr_t)back * 8;
        uint32_t cb = 0, cc = 0;
        if (!rd(base - 8, cb) || !rd(base - 4, cc)) return false;
        if (cb > 8192) continue;
        if (cc == 0 || cc > 0x20000) continue;      // FName block = 2*65536 = 0x20000
        uintptr_t b0 = 0;
        if (!rd(base, b0) || !ptrOk(b0)) continue;
        if (!looksLikeNameBlock(b0, 6)) continue;
        cacheBlocks(base);
        std::string n0 = fname(0);
        L(@"[%s] HUNT hit: pool=%p (back=%d) cb=%u cc=0x%x fname(0)='%s'",
          tag, (void*)base, back, cb, cc, n0.c_str());
        g_pool = base;
        return true;
    }
    return false;
}

// 全内存找 Blocks[]：候选指针指向的块必须像 FName 表
static bool findPoolLoose(const std::vector<Region>& rs, int minBlk, const char* tag) {
    const size_t CH = 1u << 20;
    std::vector<uint8_t> buf(CH + 64);
    int hits = 0;
    for (auto& r : rs) {
        if ((size_t)(r.e - r.s) < 0x10000) continue;
        for (uintptr_t a = r.s; a + 8 < r.e; a += CH) {
            size_t want = (size_t)std::min<uintptr_t>(CH + 8, r.e - a);
            vm_size_t got = 0;
            if (vm_read_overwrite(mach_task_self(), (vm_address_t)a, (vm_size_t)want,
                                  (vm_address_t)buf.data(), &got) != KERN_SUCCESS || got < 16)
                continue;
            size_t n = (size_t)got;
            for (size_t i = 0; i + 8 <= n; i += 8) {
                uintptr_t b0 = 0;
                memcpy(&b0, &buf[i], 8);
                if (b0 < 0x100000000ULL || (b0 >> 48) || (b0 & 0xF)) continue;
                if (!looksLikeNameBlock(b0, minBlk)) continue;
                hits++;
                uintptr_t arr = a + i;
                uint32_t cb = 0, cc = 0;
                rd(arr - 8, cb); rd(arr - 4, cc);
                L(@"[%s] name-block candidate arr=%p block0=%p cb=%u cc=0x%x", tag, (void*)arr, (void*)b0, cb, cc);
                if (hits <= 6) logHex(b0, 0, 0x30);
                if (huntPoolFrom(arr, tag)) return true;
                if (acceptBlocks(arr, false)) return true;
                if (hits > 60) return false;
            }
        }
    }
    L(@"[%s] name-block candidates=%d", tag, hits);
    return false;
}

// 全内存找 GUObjectArray：靠 vtable 必须在 image 内来验证，不需要 GNames
static bool findObjectsLoose(const std::vector<Region>& rs) {
    const size_t CH = 1u << 20;
    std::vector<uint8_t> buf(CH + 64);
    for (auto& r : rs) {
        if ((size_t)(r.e - r.s) < 0x10000) continue;
        for (uintptr_t a = r.s; a + 0x40 < r.e; a += CH) {
            size_t want = (size_t)std::min<uintptr_t>(CH + 0x40, r.e - a);
            vm_size_t got = 0;
            if (vm_read_overwrite(mach_task_self(), (mach_vm_address_t)a, (vm_size_t)want,
                                  (vm_address_t)buf.data(), &got) != KERN_SUCCESS || got < 0x40)
                continue;
            size_t n = (size_t)got;
            for (size_t i = 0; i + 0x38 <= n; i += 8) {
                uintptr_t objs = 0;
                uint32_t mx = 0, nm = 0;
                memcpy(&objs, &buf[i + 0x10], 8);
                memcpy(&mx, &buf[i + 0x20], 4);
                memcpy(&nm, &buf[i + 0x24], 4);
                if (objs < 0x100000000ULL || (objs >> 48) || (objs & 7)) continue;
                if (nm < 5000 || nm > 4000000 || mx < nm) continue;
                uintptr_t c0 = 0;
                if (!rd(objs, c0) || !c0) continue;
                for (uint64_t st : {(uint64_t)0x18, (uint64_t)0x10}) {
                    int good = 0;
                    for (int k = 0; k < 16; k++) {
                        uintptr_t o = 0, vt = 0, cl = 0, cvt = 0;
                        if (!rd(c0 + (uintptr_t)k * st, o) || !o) continue;
                        if (!rd(o, vt) || !inImage(vt)) continue;          // vtable 必须在 image 内
                        if (!rd(o + 0x10, cl) || !cl) continue;
                        if (!rd(cl, cvt) || !inImage(cvt)) continue;       // class 的 vtable 也必须在
                        good++;
                    }
                    if (good < 12) continue;
                    uintptr_t p2 = a + i;
                    L(@"OBJARRAY(vtable-verified) @%p ObjObjects=%p Num=%u Max=%u stride=0x%llx good=%d/16",
                      (void*)p2, (void*)objs, nm, mx, (unsigned long long)st, good);
                    g_uarr = p2; g_objs = objs; g_numEl = nm;
                    rd(p2 + 0x28, g_numCh); rd(p2 + 0x2C, g_numCh);
                    g_maxEl = mx; g_stride = st; g_objsOK = 1;
                    return true;
                }
            }
        }
    }
    L(@"OBJARRAY(vtable-verified): not found");
    return false;
}

// 诊断：__DATA 里 "None" 到底长什么样
static void scanForNone(void) {
    for (auto& sg : g_segs) {
        size_t sz = (size_t)(sg.second - sg.first);
        if (sz < 0x10000 || sz > (32u << 20)) continue;
        std::vector<uint8_t> b(sz, 0);
        vm_size_t got = 0;
        if (vm_read_overwrite(mach_task_self(), (vm_address_t)sg.first, (vm_size_t)sz,
                              (vm_address_t)b.data(), &got) != KERN_SUCCESS) continue;
        int shown = 0;
        for (size_t i = 0; i + 8 < (size_t)got && shown < 8; i++) {
            if (b[i]=='N'&&b[i+1]=='o'&&b[i+2]=='n'&&b[i+3]=='e'&&b[i+4]==0) {
                uintptr_t addr = sg.first + i;
                L(@"None @%p (seg+0x%zx)", (void*)addr, i);
                logHex(addr, 0x18, 0x18);
                shown++;
            }
        }
        L(@"scanForNone: seg %p +0x%zx shown=%d", (void*)sg.first, sz, shown);
    }
}


// ============ 静态 ADRP 热点候选（从 Evolution 二进制扫出，相对 __DATA 段起始） ============
static const uint32_t kHotPool[] = {
    0x2a8d00, 0x2a8cc0, 0x24e000, 0x019000, 0x253d60, 0x097050, 0x097068,
    0x049000, 0x2a8000, 0x222940, 0x2aa058, 0x01aea0, 0x222960, 0x24fb50,
    0x019ca0, 0x012000, 0x253cd0, 0x00b000, 0x325000, 0x061000, 0x0517a0,
    0x04d370, 0x01ade8, 0x229000, 0x21a000, 0x222000, 0x019cc0, 0x0b9000,
    0x254038, 0x2a6000, 0x097038, 0x10e8b0, 0x050000, 0x2a3340, 0x2a1000,
    0x0cd000, 0x21bcf8, 0x253d30, 0x040000, 0x222950,
};

// 验证 P 是不是 FNamePool：结构合理 + Blocks[0] 像 FName 表（不需要 "None"）
static bool verifyPool(uintptr_t P) {
    uint32_t cb = 0, cc = 0;
    if (!rd(P + 8, cb) || !rd(P + 12, cc)) return false;
    if (cb > 4096 || cc < 0x40 || cc > 0x10000) return false;
    uintptr_t b0 = 0;
    if (!rd(P + 0x10, b0) || !b0 || (b0 & 7)) return false;
    return looksLikeNameBlock(b0, 5);
}

static bool probeHotPool(void) {
    uintptr_t dataBase = g_base + 0x6060000;    // __DATA vmaddr - __TEXT vmaddr
    L(@"probeHotPool: dataBase=%p (%zu 个热点)", (void*)dataBase,
      sizeof(kHotPool) / sizeof(kHotPool[0]));
    for (uint32_t off : kHotPool) {
        uintptr_t a = dataBase + off;
        for (int k = 0; k <= 24; k++) {
            uintptr_t P = a - 0x10 - (uintptr_t)k * 8;
            if (verifyPool(P)) {
                uint32_t cb = 0, cc = 0;
                rd(P + 8, cb); rd(P + 12, cc);
                L(@"HOT-POOL HIT: pool=%p  (__DATA+0x%x, k=%d)  CurrentBlock=%u Cursor=0x%x",
                  (void*)P, off, k, cb, cc);
                cacheBlocks(P);
                g_pool = P;
                return true;
            }
        }
    }
    L(@"probeHotPool: 全部热点都不匹配");
    return false;
}


// 全内存搜 "None"，靠 header(Len==4) 认出真正的 FNameEntry，再反推 Blocks[]
static void scanNoneGlobal(void) {
    static bool done = false;
    if (done) return;
    done = true;
    auto rs = rwRegions();
    std::vector<uintptr_t> hits;
    scanMem(rs, "None", 4, 1, hits, 600);
    L(@"scanNoneGlobal: regions=%zu  'None' hits=%zu", rs.size(), hits.size());
    int real = 0;
    for (size_t i = 0; i < hits.size() && real < 6; i++) {
        uintptr_t h = hits[i];
        uint16_t raw = 0;
        if (!rd(h - 2, raw)) continue;
        int wide = raw & 1;
        int len  = (raw >> 6) & 0x3FF;
        if (wide || len != 4) continue;           // 前面 2 字节必须是 Len==4 的 header
        char nx4[5] = {0};
        if (!sr(h + 4, nx4, 4)) continue;         // "None" 后面得接着下一个 entry 的开头
        real++;
        uintptr_t entry = h - 2;
        L(@"  *** FName 'None' entry @%p header=0x%04x  next4=%02x %02x %02x %02x ***",
          (void*)entry, raw, (unsigned char)nx4[0], (unsigned char)nx4[1],
          (unsigned char)nx4[2], (unsigned char)nx4[3]);
        logHex(entry, 0x10, 0x50);
        // 直接以这个 entry 为 Blocks[0]，往前找谁指着它
        std::vector<uintptr_t> arrs;
        uint64_t pat = (uint64_t)entry;
        scanMem(rs, &pat, 8, 8, arrs, 12);
        L(@"    指向该 entry 的指针数=%zu", arrs.size());
        for (size_t k = 0; k < arrs.size() && k < 4; k++) {
            L(@"      arr=%p", (void*)arrs[k]);
            if (huntPoolFrom(arrs[k], "none-global")) return;
        }
    }
    L(@"scanNoneGlobal: real FName 'None' entries=%d", real);
}


// ============ 硬编码定位（从运行时 __DATA 转储精确算出） ============
// __DATA+0x2a3340 处是 FChunkedFixedUObjectArray:
//   ObjObjects=0x11425e120 Max=196608 Num=88363 MaxChunks=3 NumChunks=2
// ObjObjects 在 FUObjectArray+0x10 -> FUObjectArray = __DATA+0x2a3330
// 静态 vmaddr = 0x106060000 + 0x2a3330 = 0x106303330 ; 相对 __TEXT = 0x6303330
#define GUOBJ_OFF 0x6303330ULL

static bool probeFixedUObj(void) {
    uintptr_t P = g_base + (uintptr_t)GUOBJ_OFF;
    uintptr_t objs = 0;
    uint32_t mx = 0, nm = 0, nc = 0;
    if (!rd(P + 0x10, objs) || !ptrOk(objs)) return false;
    if (!rd(P + 0x20, mx) || !rd(P + 0x24, nm)) return false;
    if (!rd(P + 0x2C, nc)) return false;
    if (nm < 1000 || nm > 4000000 || mx < nm || nc < 1 || nc > 0x40) return false;
    g_uarr = P; g_objs = objs; g_maxEl = mx; g_numEl = nm; g_numCh = nc;
    g_stride = 0x18;
    L(@"FIXED GUObjectArray HIT: %p  ObjObjects=%p  Num=%u Max=%u Chunks=%u",
      (void*)P, (void*)objs, nm, mx, nc);
    return true;
}

// 不依赖 GNames 的原始读取
struct RawObj { uintptr_t addr = 0, cls = 0, outer = 0; uint32_t ni = 0; int32_t nn = 0; };

static bool rawAt(uint32_t i, RawObj& o) {
    uint32_t ci = i >> 16, ii = i & 0xFFFF;
    if (!g_objs || ci >= g_numCh) return false;
    uintptr_t c = 0;
    if (!rd(g_objs + (uintptr_t)ci * 8, c) || !c) return false;
    uintptr_t a = 0;
    if (!rd(c + (uintptr_t)ii * g_stride, a) || !a) return false;
    uint8_t b[0x28];
    if (!sr(a, b, sizeof b)) return false;
    o.addr = a;
    o.cls   = *(uintptr_t*)(b + 0x10);
    o.ni    = *(uint32_t*)(b + 0x18);
    o.nn    = (int32_t)*(uint32_t*)(b + 0x1C);
    o.outer = *(uintptr_t*)(b + 0x20);
    return true;
}

static void dumpRawObjects(void) {
    secBegin(@"ue_raw.txt");
    L(@"---- RAW OBJECTS (no GNames) ----");
    std::unordered_map<uintptr_t, int> hist;
    std::unordered_map<uintptr_t, uintptr_t> clsOwner;
    int n = 0;
    for (uint32_t i = 0; i < g_numEl; i++) {
        RawObj o;
        if (!rawAt(i, o)) continue;
        n++;
        hist[o.cls]++;
        if (!clsOwner.count(o.cls)) clsOwner[o.cls] = o.addr;
        if (n <= 3000)
            L(@"[%06u] %p  cls=%p  nameIdx=0x%x  num=%d  outer=%p",
              i, (void*)o.addr, (void*)o.cls, o.ni, o.nn, (void*)o.outer);
    }
    L(@"raw objects = %d, unique classes = %zu", n, hist.size());
    std::vector<std::pair<uintptr_t,int>> v(hist.begin(), hist.end());
    std::sort(v.begin(), v.end(), [](auto&a, auto&b){ return a.second > b.second; });
    L(@"---- class histogram (top 80) ----");
    for (size_t i = 0; i < v.size() && i < 80; i++)
        L(@"  cls=%p  count=%d", (void*)v[i].first, v[i].second);
    secEnd();
}

// ---------------------------------------------------------------- seg dump
static void dumpDataSeg(void) {
    NSString* doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,
                                                        NSUserDomainMask, YES).firstObject;
    setStatus(@"Dumping __DATA segments…", -1);
    NSString* out = [doc stringByAppendingPathComponent:@"ued_data.bin"];
    FILE* f = fopen(out.UTF8String, "wb");
    if (!f) { L(@"dumpDataSeg: cannot open"); return; }
    NSMutableString* meta = [NSMutableString string];
    [meta appendFormat:@"base=0x%lx\n", (unsigned long)g_base];
    for (auto& sg : g_segs) {
        size_t sz = (size_t)(sg.second - sg.first);
        if (sz < 0x10000 || sz > (32u << 20)) continue;
        std::vector<uint8_t> buf(sz, 0);
        size_t off = 0;
        while (off < sz) {
            size_t chunk = std::min<size_t>(1u << 20, sz - off);
            vm_size_t g2 = 0;
            if (vm_read_overwrite(mach_task_self(), (vm_address_t)(sg.first + off),
                                  (vm_size_t)chunk, (vm_address_t)(buf.data() + off),
                                  &g2) != KERN_SUCCESS) break;
            off += chunk;
        }
        [meta appendFormat:@"seg 0x%lx +0x%zx (file off 0x%lx)\n",
            (unsigned long)sg.first, sz,
            (unsigned long)ftell(f)];
        fwrite(buf.data(), 1, buf.size(), f);
    }
    fclose(f);
    [meta writeToFile:[doc stringByAppendingPathComponent:@"ued_data.meta.txt"]
           atomically:YES encoding:NSUTF8StringEncoding error:nil];
    L(@"dumped __DATA segs -> %@", out);
}

// ---------------------------------------------------------------- worker (后台线程, 不卡游戏)
static void resetState(void) {
    g_segs.clear();
    g_pool = g_objs = g_uarr = 0;
    g_stride = 0x18;
    memset(g_blocks, 0, sizeof g_blocks);
    g_numEl = g_numCh = g_maxEl = 0;
    g_poolOK = g_objsOK = g_objN = g_clsN = 0;
    g_metaNi = 0;
    g_hdrOff = 0;
    g_verboseSegs = true;
}

static void dumpWorker(void) {
    @autoreleasepool {
        resetState();
        g_state = 1;
        setStatus(@"Starting…", 0.02);
        @synchronized (g_lock) {
            [g_tail removeAllObjects]; g_tailVer++;
            if (g_fp) { fclose(g_fp); g_fp = NULL; }
            g_fp = fopen(g_path.UTF8String, "w");
        }
        L(@"dumper started -> %@", g_path);

        const int kTries = 6;
        bool rawDone = false;
        for (int tries = 0; tries < kTries && !g_pool; tries++) {
            setStatus([NSString stringWithFormat:@"Scanning memory (%d/%d)…", tries + 1, kTries],
                      0.05 + 0.03 * tries);
            collectSegs();
            bool fixedOK = probeFixedUObj();                 // 硬编码 GUObjectArray（已知）
            if (fixedOK && !rawDone) {
                rawDone = true;
                setStatus(@"Reading raw objects…", -1);
                dumpRawObjects();
            }
            bool ok = probeHotPool();                        // 静态热点
            if (!ok) ok = findPool(tries >= 1);
            if (!ok) {
                // 结构特征兜底: 不依赖 "None" 字符串
                std::vector<Region> dr;
                for (auto& sg : g_segs) dr.push_back({sg.first, sg.second});
                ok = findPoolLoose(dr, 4, "pool-data");
                if (!ok) ok = findPoolLoose(rwRegions(), 4, "pool-heap");
                if (!ok) scanForNone();
            }
            if (ok || g_pool) break;
            if (tries + 1 < kTries) {
                L(@"FNamePool not ready, retry %d/%d in 10s", tries + 1, kTries);
                setStatus(@"Waiting for the game to build GNames…", -1);
                [NSThread sleepForTimeInterval:10.0];
            }
        }
        if (!g_pool) {
            L(@"GNames 定位失败 %d 次 -> 全内存搜 None + dump __DATA 段", kTries);
            setStatus(@"Fallback: scanning for 'None'…", 0.3);
            scanNoneGlobal();
            dumpDataSeg();
        }

        setStatus(@"Dumping…", 0.3);
        @try { doDump(); }
        @catch (NSException* e) { L(@"EXCEPTION: %@", e); }
        @catch (...) { L(@"EXCEPTION: C++"); }
        secEnd();

        bool good = g_poolOK && g_objsOK;
        L(@"objects=%d classes=%d GNames=%@ GObjectArray=%@", g_objN, g_clsN,
          g_poolOK ? @"OK" : @"FAIL", g_objsOK ? @"OK" : @"FAIL");
        g_prog = 1.0;
        g_state = good ? 2 : 3;
        setStatus(good ? @"Done — ready to export" : @"Finished (incomplete) — see log", 1.0);
        @synchronized (g_lock) { if (g_fp) { fclose(g_fp); g_fp = NULL; } }
    }
    g_running = false;
}

static dispatch_queue_t workQueue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        dispatch_queue_attr_t a =
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_UTILITY, 0);
        q = dispatch_queue_create("ued.dump", a);
    });
    return q;
}

static void startDump(void) {
    bool expected = false;
    if (!g_running.compare_exchange_strong(expected, true)) return;   // 正在跑
    dispatch_async(workQueue(), ^{ dumpWorker(); });
}

// ================================================================ 悬浮菜单 UI
static UIColor* RGBA(CGFloat r, CGFloat g, CGFloat b, CGFloat a) {
    return [UIColor colorWithRed:r green:g blue:b alpha:a];
}
#define UE_ACCENT RGBA(0.45, 0.38, 1.00, 1)
#define UE_GREEN  RGBA(0.18, 0.74, 0.50, 1)

static void smooth(UIView* v, CGFloat r) {
    v.layer.cornerRadius = r;
    if (@available(iOS 13.0, *)) v.layer.cornerCurve = kCACornerCurveContinuous;
}

static UILabel* mkLabel(NSString* t, CGFloat sz, UIFontWeight w, UIColor* c) {
    UILabel* l = [UILabel new];
    l.translatesAutoresizingMaskIntoConstraints = NO;
    l.text = t;
    l.font = [UIFont systemFontOfSize:sz weight:w];
    l.textColor = c;
    return l;
}

static UIStackView* mkStack(UILayoutConstraintAxis ax, CGFloat sp) {
    UIStackView* s = [UIStackView new];
    s.translatesAutoresizingMaskIntoConstraints = NO;
    s.axis = ax;
    s.spacing = sp;
    return s;
}

static UIView* wrapCard(UIView* inner, UIEdgeInsets in) {
    UIView* c = [UIView new];
    c.translatesAutoresizingMaskIntoConstraints = NO;
    c.backgroundColor = [UIColor colorWithWhite:1 alpha:0.07];
    smooth(c, 14);
    inner.translatesAutoresizingMaskIntoConstraints = NO;
    [c addSubview:inner];
    [NSLayoutConstraint activateConstraints:@[
        [inner.topAnchor      constraintEqualToAnchor:c.topAnchor      constant:in.top],
        [inner.leadingAnchor  constraintEqualToAnchor:c.leadingAnchor  constant:in.left],
        [inner.trailingAnchor constraintEqualToAnchor:c.trailingAnchor constant:-in.right],
        [inner.bottomAnchor   constraintEqualToAnchor:c.bottomAnchor   constant:-in.bottom],
    ]];
    return c;
}

static UIWindow* keyWin(void) {
    UIApplication* app = UIApplication.sharedApplication;
    if (!app) return nil;
    UIWindow* best = nil;
    for (UIScene* sc in app.connectedScenes) {
        if (![sc isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow* w in ((UIWindowScene*)sc).windows) {
            if (w.isKeyWindow) return w;
            if (!best && !w.hidden && w.windowLevel == UIWindowLevelNormal) best = w;
        }
    }
    if (!best && [app.delegate respondsToSelector:@selector(window)]) best = [app.delegate window];
    return best;
}

static UIViewController* topVC(void) {
    UIViewController* v = keyWin().rootViewController;
    while (v.presentedViewController) v = v.presentedViewController;
    return v;
}

static unsigned long long fileSize(NSString* name) {
    NSDictionary* a = [NSFileManager.defaultManager attributesOfItemAtPath:pathFor(name) error:nil];
    return a ? [a fileSize] : 0;
}

static NSString* fmtSize(unsigned long long b) {
    if (b < 1024ULL)    return [NSString stringWithFormat:@"%llu B", b];
    if (b < 1048576ULL) return [NSString stringWithFormat:@"%.1f KB", b / 1024.0];
    return [NSString stringWithFormat:@"%.1f MB", b / 1048576.0];
}

static NSString* tailText(void) {
    NSArray* copy = nil;
    @synchronized (g_lock) { copy = [g_tail copy]; }
    return [copy componentsJoinedByString:@"\n"];
}

@interface UEMenu : NSObject
@property (nonatomic, strong) UIView* fab;
@property (nonatomic, strong) UIView* fabDot;
@property (nonatomic, strong) UIView* panel;
@property (nonatomic, strong) UIView* dot;
@property (nonatomic, strong) UILabel* statusLbl;
@property (nonatomic, strong) UIProgressView* progress;
@property (nonatomic, strong) NSArray<UILabel*>* chipVals;
@property (nonatomic, strong) UITextView* logView;
@property (nonatomic, strong) UIButton* runBtn;
@property (nonatomic, strong) UIButton* clipBtn;
@property (nonatomic, strong) UIButton* allBtn;
@property (nonatomic, strong) UIButton* shareBtn;
@property (nonatomic, strong) NSArray<UIButton*>* expBtns;
@property (nonatomic, strong) NSArray<NSDictionary*>* items;
@property (nonatomic, assign) BOOL isOpen;
@property (nonatomic, assign) unsigned lastTailVer;
@property (nonatomic, assign) CGSize lastSize;
+ (instancetype)shared;
- (void)install;
- (void)btnDown:(UIButton*)b;
- (void)btnUp:(UIButton*)b;
- (void)tapFab;
- (void)panFab:(UIPanGestureRecognizer*)g;
- (void)panPanel:(UIPanGestureRecognizer*)g;
- (void)hidePanel;
- (void)runTapped;
- (void)copyTapped;
- (void)exportTapped:(UIButton*)b;
- (void)exportAllTapped;
- (void)shareTapped;
- (void)tick;
@end

@implementation UEMenu

+ (instancetype)shared {
    static UEMenu* m; static dispatch_once_t once;
    dispatch_once(&once, ^{ m = [UEMenu new]; });
    return m;
}

// ---------- 构建 ----------
- (UIButton*)mkBtn:(NSString*)title bg:(UIColor*)bg fg:(UIColor*)fg size:(CGFloat)sz action:(SEL)sel tag:(NSInteger)tag {
    UIButton* b = [UIButton buttonWithType:UIButtonTypeCustom];
    b.translatesAutoresizingMaskIntoConstraints = NO;
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:fg forState:UIControlStateNormal];
    [b setTitleColor:[fg colorWithAlphaComponent:0.4] forState:UIControlStateDisabled];
    b.titleLabel.font = [UIFont systemFontOfSize:sz weight:UIFontWeightSemibold];
    b.titleLabel.adjustsFontSizeToFitWidth = YES;
    b.titleLabel.minimumScaleFactor = 0.7;
    b.backgroundColor = bg;
    b.tag = tag;
    smooth(b, 12);
    [b.heightAnchor constraintEqualToConstant:38].active = YES;
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    [b addTarget:self action:@selector(btnDown:)
        forControlEvents:UIControlEventTouchDown | UIControlEventTouchDragEnter];
    [b addTarget:self action:@selector(btnUp:)
        forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside |
                         UIControlEventTouchCancel | UIControlEventTouchDragExit];
    return b;
}

- (CGSize)panelSizeFor:(UIWindow*)w {
    UIEdgeInsets si = w.safeAreaInsets;
    CGFloat W = MIN(340.0, w.bounds.size.width - 24.0);
    CGFloat H = MIN(560.0, w.bounds.size.height - si.top - si.bottom - 24.0);
    return CGSizeMake(MAX(W, 240.0), MAX(H, 260.0));
}

- (void)install {
    if (self.fab) return;
    UIWindow* w = keyWin();
    if (!w || !w.rootViewController) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [self install]; });
        return;
    }
    self.items = @[
        @{@"t": @"Full dump", @"f": @[@"ue_dump.txt"]},
        @{@"t": @"Objects",   @"f": @[@"ue_objects.txt"]},
        @{@"t": @"Classes",   @"f": @[@"ue_classes.txt"]},
        @{@"t": @"Offsets",   @"f": @[@"ue_offsets.txt"]},
        @{@"t": @"Raw",       @"f": @[@"ue_raw.txt"]},
        @{@"t": @"Data seg",  @"f": @[@"ued_data.bin", @"ued_data.meta.txt"]},
    ];
    [self buildPanelIn:w];
    [self buildFabIn:w];
    self.isOpen = YES;
    self.lastSize = w.bounds.size;
    NSTimer* t = [NSTimer timerWithTimeInterval:0.4 target:self selector:@selector(tick)
                                       userInfo:nil repeats:YES];
    [[NSRunLoop mainRunLoop] addTimer:t forMode:NSRunLoopCommonModes];
    [self tick];
}

- (void)buildFabIn:(UIWindow*)w {
    UIEdgeInsets si = w.safeAreaInsets;
    UIView* f = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 54, 54)];
    f.center = CGPointMake(w.bounds.size.width - si.right - 8 - 27, si.top + 150);
    f.layer.shadowColor = UIColor.blackColor.CGColor;
    f.layer.shadowOpacity = 0.4;
    f.layer.shadowRadius = 10;
    f.layer.shadowOffset = CGSizeMake(0, 4);

    CAGradientLayer* g = [CAGradientLayer layer];
    g.frame = f.bounds;
    g.colors = @[(id)RGBA(0.58, 0.38, 1.0, 1).CGColor, (id)RGBA(0.22, 0.56, 1.0, 1).CGColor];
    g.startPoint = CGPointMake(0, 0);
    g.endPoint = CGPointMake(1, 1);
    g.cornerRadius = 27;
    [f.layer addSublayer:g];

    UILabel* l = [[UILabel alloc] initWithFrame:f.bounds];
    l.text = @"UE";
    l.textAlignment = NSTextAlignmentCenter;
    l.textColor = UIColor.whiteColor;
    l.font = [UIFont systemFontOfSize:17 weight:UIFontWeightHeavy];
    [f addSubview:l];

    UIView* d = [[UIView alloc] initWithFrame:CGRectMake(54 - 16, 1, 14, 14)];
    d.layer.cornerRadius = 7;
    d.layer.borderWidth = 2;
    d.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.95].CGColor;
    d.backgroundColor = UIColor.grayColor;
    [f addSubview:d];
    self.fabDot = d;

    [f addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(tapFab)]];
    [f addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(panFab:)]];
    self.fab = f;
    [w addSubview:f];
}

- (void)buildPanelIn:(UIWindow*)w {
    UIEdgeInsets si = w.safeAreaInsets;
    CGSize sz = [self panelSizeFor:w];
    UIView* p = [[UIView alloc] initWithFrame:CGRectMake((w.bounds.size.width - sz.width) / 2,
                                                         si.top + 16, sz.width, sz.height)];
    p.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    p.layer.shadowColor = UIColor.blackColor.CGColor;
    p.layer.shadowOpacity = 0.45;
    p.layer.shadowRadius = 24;
    p.layer.shadowOffset = CGSizeMake(0, 10);
    self.panel = p;

    UIVisualEffectView* blur = [[UIVisualEffectView alloc]
        initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemMaterialDark]];
    blur.frame = p.bounds;
    blur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    blur.clipsToBounds = YES;
    smooth(blur, 24);
    blur.layer.borderWidth = 0.5;
    blur.layer.borderColor = [UIColor colorWithWhite:1 alpha:0.18].CGColor;
    [p addSubview:blur];

    UIView* tint = [[UIView alloc] initWithFrame:blur.bounds];
    tint.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    tint.backgroundColor = RGBA(0.05, 0.05, 0.10, 0.38);
    [blur.contentView addSubview:tint];

    UIView* cv = blur.contentView;

    // ----- header (可拖动) -----
    UIView* header = [UIView new];
    header.translatesAutoresizingMaskIntoConstraints = NO;
    [cv addSubview:header];
    UIView* grab = [UIView new];
    grab.translatesAutoresizingMaskIntoConstraints = NO;
    grab.backgroundColor = [UIColor colorWithWhite:1 alpha:0.25];
    grab.layer.cornerRadius = 2;
    [header addSubview:grab];
    UILabel* title = mkLabel(@"UE Dumper", 17, UIFontWeightBold, UIColor.whiteColor);
    UILabel* sub = mkLabel(@"Unreal Engine 5 · iOS", 11, UIFontWeightMedium, [UIColor colorWithWhite:1 alpha:0.55]);
    [header addSubview:title];
    [header addSubview:sub];
    UIButton* mb = [UIButton buttonWithType:UIButtonTypeCustom];
    mb.translatesAutoresizingMaskIntoConstraints = NO;
    mb.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
    smooth(mb, 16);
    UIImage* ic = [UIImage systemImageNamed:@"chevron.down"];
    if (ic) { [mb setImage:ic forState:UIControlStateNormal]; mb.tintColor = [UIColor colorWithWhite:1 alpha:0.85]; }
    else    { [mb setTitle:@"–" forState:UIControlStateNormal]; }
    [mb addTarget:self action:@selector(hidePanel) forControlEvents:UIControlEventTouchUpInside];
    [header addSubview:mb];
    UIView* sep = [UIView new];
    sep.translatesAutoresizingMaskIntoConstraints = NO;
    sep.backgroundColor = [UIColor colorWithWhite:1 alpha:0.08];
    [header addSubview:sep];
    [header addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(panPanel:)]];

    UIScrollView* scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.alwaysBounceVertical = YES;
    scroll.showsVerticalScrollIndicator = NO;
    [cv addSubview:scroll];

    [NSLayoutConstraint activateConstraints:@[
        [header.topAnchor      constraintEqualToAnchor:cv.topAnchor],
        [header.leadingAnchor  constraintEqualToAnchor:cv.leadingAnchor],
        [header.trailingAnchor constraintEqualToAnchor:cv.trailingAnchor],
        [header.heightAnchor   constraintEqualToConstant:58],
        [grab.topAnchor        constraintEqualToAnchor:header.topAnchor constant:6],
        [grab.centerXAnchor    constraintEqualToAnchor:header.centerXAnchor],
        [grab.widthAnchor      constraintEqualToConstant:36],
        [grab.heightAnchor     constraintEqualToConstant:4],
        [title.leadingAnchor   constraintEqualToAnchor:header.leadingAnchor constant:18],
        [title.topAnchor       constraintEqualToAnchor:header.topAnchor constant:15],
        [sub.leadingAnchor     constraintEqualToAnchor:title.leadingAnchor],
        [sub.topAnchor         constraintEqualToAnchor:title.bottomAnchor constant:1],
        [mb.trailingAnchor     constraintEqualToAnchor:header.trailingAnchor constant:-14],
        [mb.centerYAnchor      constraintEqualToAnchor:header.centerYAnchor constant:3],
        [mb.widthAnchor        constraintEqualToConstant:32],
        [mb.heightAnchor       constraintEqualToConstant:32],
        [sep.leadingAnchor     constraintEqualToAnchor:header.leadingAnchor],
        [sep.trailingAnchor    constraintEqualToAnchor:header.trailingAnchor],
        [sep.bottomAnchor      constraintEqualToAnchor:header.bottomAnchor],
        [sep.heightAnchor      constraintEqualToConstant:0.5],
        [scroll.topAnchor      constraintEqualToAnchor:header.bottomAnchor],
        [scroll.leadingAnchor  constraintEqualToAnchor:cv.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:cv.trailingAnchor],
        [scroll.bottomAnchor   constraintEqualToAnchor:cv.bottomAnchor],
    ]];

    // ----- body -----
    UIStackView* st = mkStack(UILayoutConstraintAxisVertical, 10);
    [scroll addSubview:st];
    [NSLayoutConstraint activateConstraints:@[
        [st.topAnchor      constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor constant:12],
        [st.bottomAnchor   constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-16],
        [st.leadingAnchor  constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:14],
        [st.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-14],
        [st.widthAnchor    constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-28],
    ]];

    // 状态卡片
    self.dot = [UIView new];
    self.dot.translatesAutoresizingMaskIntoConstraints = NO;
    self.dot.layer.cornerRadius = 5;
    self.dot.backgroundColor = UIColor.grayColor;
    [self.dot.widthAnchor constraintEqualToConstant:10].active = YES;
    [self.dot.heightAnchor constraintEqualToConstant:10].active = YES;
    self.statusLbl = mkLabel(@"Idle", 13, UIFontWeightMedium, UIColor.whiteColor);
    self.statusLbl.numberOfLines = 2;
    UIStackView* r1 = mkStack(UILayoutConstraintAxisHorizontal, 8);
    r1.alignment = UIStackViewAlignmentCenter;
    [r1 addArrangedSubview:self.dot];
    [r1 addArrangedSubview:self.statusLbl];
    self.progress = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    self.progress.translatesAutoresizingMaskIntoConstraints = NO;
    self.progress.progressTintColor = UE_ACCENT;
    self.progress.trackTintColor = [UIColor colorWithWhite:1 alpha:0.12];
    UIStackView* sc = mkStack(UILayoutConstraintAxisVertical, 10);
    [sc addArrangedSubview:r1];
    [sc addArrangedSubview:self.progress];
    [st addArrangedSubview:wrapCard(sc, UIEdgeInsetsMake(12, 12, 12, 12))];

    // 统计 chips
    UIStackView* cr = mkStack(UILayoutConstraintAxisHorizontal, 8);
    cr.distribution = UIStackViewDistributionFillEqually;
    NSMutableArray<UILabel*>* vals = [NSMutableArray array];
    for (NSString* cap in @[@"Objects", @"Classes", @"GNames", @"GObjects"]) {
        UILabel* v = mkLabel(@"–", 15, UIFontWeightBold, UIColor.whiteColor);
        v.textAlignment = NSTextAlignmentCenter;
        v.adjustsFontSizeToFitWidth = YES;
        v.minimumScaleFactor = 0.6;
        UILabel* k = mkLabel(cap, 9.5, UIFontWeightMedium, [UIColor colorWithWhite:1 alpha:0.55]);
        k.textAlignment = NSTextAlignmentCenter;
        UIStackView* cs = mkStack(UILayoutConstraintAxisVertical, 2);
        [cs addArrangedSubview:v];
        [cs addArrangedSubview:k];
        [cr addArrangedSubview:wrapCard(cs, UIEdgeInsetsMake(9, 4, 9, 4))];
        [vals addObject:v];
    }
    self.chipVals = vals;
    [st addArrangedSubview:cr];

    // 日志
    UITextView* tv = [UITextView new];
    tv.translatesAutoresizingMaskIntoConstraints = NO;
    tv.backgroundColor = RGBA(0, 0, 0, 0.38);
    tv.textColor = RGBA(0.55, 1.0, 0.68, 1);
    tv.font = [UIFont fontWithName:@"Menlo" size:9];
    tv.editable = NO;
    tv.textContainerInset = UIEdgeInsetsMake(8, 8, 8, 8);
    tv.indicatorStyle = UIScrollViewIndicatorStyleWhite;
    tv.text = @"waiting…";
    smooth(tv, 12);
    [tv.heightAnchor constraintEqualToConstant:150].active = YES;
    self.logView = tv;
    [st addArrangedSubview:tv];

    // 操作按钮
    self.runBtn  = [self mkBtn:@"Run dump" bg:UE_ACCENT fg:UIColor.whiteColor size:14 action:@selector(runTapped) tag:0];
    self.clipBtn = [self mkBtn:@"Copy log" bg:[UIColor colorWithWhite:1 alpha:0.12] fg:UIColor.whiteColor size:14 action:@selector(copyTapped) tag:0];
    UIStackView* ar = mkStack(UILayoutConstraintAxisHorizontal, 8);
    ar.distribution = UIStackViewDistributionFillEqually;
    [ar addArrangedSubview:self.runBtn];
    [ar addArrangedSubview:self.clipBtn];
    [st addArrangedSubview:ar];

    // 导出区
    UILabel* sec = mkLabel(@"EXPORT TO FILES", 10, UIFontWeightSemibold, [UIColor colorWithWhite:1 alpha:0.5]);
    [st addArrangedSubview:sec];
    NSMutableArray<UIButton*>* eb = [NSMutableArray array];
    for (NSUInteger i = 0; i < self.items.count; i += 2) {
        UIStackView* row = mkStack(UILayoutConstraintAxisHorizontal, 8);
        row.distribution = UIStackViewDistributionFillEqually;
        for (NSUInteger j = i; j < i + 2 && j < self.items.count; j++) {
            UIButton* b = [self mkBtn:self.items[j][@"t"] bg:[UIColor colorWithWhite:1 alpha:0.10]
                                   fg:UIColor.whiteColor size:12.5 action:@selector(exportTapped:) tag:(NSInteger)j];
            [row addArrangedSubview:b];
            [eb addObject:b];
        }
        [st addArrangedSubview:row];
    }
    self.expBtns = eb;
    self.allBtn   = [self mkBtn:@"Export all → Files" bg:UE_GREEN fg:UIColor.whiteColor size:13.5 action:@selector(exportAllTapped) tag:0];
    self.shareBtn = [self mkBtn:@"Share…" bg:[UIColor colorWithWhite:1 alpha:0.12] fg:UIColor.whiteColor size:13.5 action:@selector(shareTapped) tag:0];
    UIStackView* er = mkStack(UILayoutConstraintAxisHorizontal, 8);
    [er addArrangedSubview:self.allBtn];
    [er addArrangedSubview:self.shareBtn];
    [self.shareBtn.widthAnchor constraintEqualToConstant:90].active = YES;
    [st addArrangedSubview:er];

    UILabel* hint = mkLabel(@"Pick a destination in the Files sheet (iCloud Drive / On My iPhone). Files are also kept in the app's Documents folder.",
                            10, UIFontWeightRegular, [UIColor colorWithWhite:1 alpha:0.4]);
    hint.numberOfLines = 0;
    [st addArrangedSubview:hint];

    [w addSubview:p];
}

// ---------- 交互 ----------
- (void)haptic {
    UIImpactFeedbackGenerator* g = [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleLight];
    [g impactOccurred];
}

- (void)btnDown:(UIButton*)b {
    [UIView animateWithDuration:0.12 animations:^{ b.transform = CGAffineTransformMakeScale(0.96, 0.96); }];
}
- (void)btnUp:(UIButton*)b {
    [UIView animateWithDuration:0.25 delay:0 usingSpringWithDamping:0.6 initialSpringVelocity:0
                        options:UIViewAnimationOptionAllowUserInteraction
                     animations:^{ b.transform = CGAffineTransformIdentity; } completion:nil];
}

- (void)showPanel:(BOOL)open {
    self.isOpen = open;
    [self haptic];
    if (open) {
        self.panel.hidden = NO;
        [self clampPanel];
        self.panel.alpha = 0;
        self.panel.transform = CGAffineTransformMakeScale(0.9, 0.9);
        [UIView animateWithDuration:0.38 delay:0 usingSpringWithDamping:0.8 initialSpringVelocity:0.4
                            options:UIViewAnimationOptionAllowUserInteraction
                         animations:^{ self.panel.alpha = 1; self.panel.transform = CGAffineTransformIdentity; }
                         completion:nil];
    } else {
        [UIView animateWithDuration:0.2 animations:^{
            self.panel.alpha = 0;
            self.panel.transform = CGAffineTransformMakeScale(0.92, 0.92);
        } completion:^(BOOL fin) { if (!self.isOpen) self.panel.hidden = YES; }];
    }
}

- (void)tapFab    { [self showPanel:!self.isOpen]; }
- (void)hidePanel { [self showPanel:NO]; }

- (void)clampPanel {
    UIView* sv = self.panel.superview;
    if (!sv) return;
    UIEdgeInsets si = sv.safeAreaInsets;
    CGSize s = self.panel.bounds.size;
    CGFloat minX = si.left + 4, maxX = sv.bounds.size.width - si.right - s.width - 4;
    CGFloat minY = si.top + 4,  maxY = sv.bounds.size.height - si.bottom - s.height - 4;
    if (maxX < minX) maxX = minX;
    if (maxY < minY) maxY = minY;
    CGFloat x = self.panel.center.x - s.width / 2, y = self.panel.center.y - s.height / 2;
    x = MIN(MAX(x, minX), maxX);
    y = MIN(MAX(y, minY), maxY);
    self.panel.center = CGPointMake(x + s.width / 2, y + s.height / 2);
}

- (void)panPanel:(UIPanGestureRecognizer*)g {
    UIView* sv = self.panel.superview;
    if (!sv) return;
    CGPoint t = [g translationInView:sv];
    self.panel.center = CGPointMake(self.panel.center.x + t.x, self.panel.center.y + t.y);
    [g setTranslation:CGPointZero inView:sv];
    [self clampPanel];
}

- (void)panFab:(UIPanGestureRecognizer*)g {
    UIView* sv = self.fab.superview;
    if (!sv) return;
    if (g.state == UIGestureRecognizerStateBegan) {
        [UIView animateWithDuration:0.15 animations:^{ self.fab.transform = CGAffineTransformMakeScale(1.1, 1.1); }];
    }
    CGPoint t = [g translationInView:sv];
    self.fab.center = CGPointMake(self.fab.center.x + t.x, self.fab.center.y + t.y);
    [g setTranslation:CGPointZero inView:sv];
    if (g.state == UIGestureRecognizerStateEnded || g.state == UIGestureRecognizerStateCancelled) {
        UIEdgeInsets si = sv.safeAreaInsets;
        CGFloat r = 27 + 8;
        CGFloat x = self.fab.center.x < CGRectGetMidX(sv.bounds)
                  ? si.left + r : sv.bounds.size.width - si.right - r;
        CGFloat y = MIN(MAX(self.fab.center.y, si.top + r), sv.bounds.size.height - si.bottom - r);
        [UIView animateWithDuration:0.4 delay:0 usingSpringWithDamping:0.72 initialSpringVelocity:0.6
                            options:UIViewAnimationOptionAllowUserInteraction
                         animations:^{
                             self.fab.transform = CGAffineTransformIdentity;
                             self.fab.center = CGPointMake(x, y);
                         } completion:nil];
    }
}

- (void)toast:(NSString*)msg {
    UIView* sv = self.panel.superview;
    if (!sv) return;
    UILabel* l = [UILabel new];
    l.text = msg;
    l.font = [UIFont systemFontOfSize:12 weight:UIFontWeightSemibold];
    l.textColor = UIColor.whiteColor;
    l.textAlignment = NSTextAlignmentCenter;
    l.backgroundColor = RGBA(0, 0, 0, 0.82);
    l.clipsToBounds = YES;
    smooth(l, 14);
    CGSize fit = [l sizeThatFits:CGSizeMake(260, 28)];
    l.frame = CGRectMake(0, 0, fit.width + 28, 28);
    CGPoint c = self.isOpen ? CGPointMake(self.panel.center.x, CGRectGetMaxY(self.panel.frame) - 40)
                            : CGPointMake(sv.bounds.size.width / 2, sv.bounds.size.height - 80);
    l.center = c;
    l.alpha = 0;
    [sv addSubview:l];
    [UIView animateWithDuration:0.2 animations:^{ l.alpha = 1; } completion:^(BOOL f) {
        [UIView animateWithDuration:0.3 delay:1.3 options:0 animations:^{ l.alpha = 0; }
                         completion:^(BOOL f2) { [l removeFromSuperview]; }];
    }];
}

- (void)runTapped {
    if (g_running.load()) return;
    startDump();
    [self toast:@"Dump started"];
}

- (void)copyTapped {
    UIPasteboard.generalPasteboard.string = tailText();
    [self toast:@"Log copied"];
}

- (NSArray<NSURL*>*)urlsForFiles:(NSArray<NSString*>*)names {
    NSMutableArray<NSURL*>* urls = [NSMutableArray array];
    for (NSString* n in names)
        if (fileSize(n) > 0) [urls addObject:[NSURL fileURLWithPath:pathFor(n)]];
    return urls;
}

- (void)exportFiles:(NSArray<NSString*>*)names {
    if (g_state == 1) { [self toast:@"Wait until the dump finishes"]; return; }
    NSArray<NSURL*>* urls = [self urlsForFiles:names];
    if (!urls.count) { [self toast:@"Nothing to export yet"]; return; }
    UIViewController* top = topVC();
    if (!top) return;
    UIDocumentPickerViewController* pk = nil;
    if (@available(iOS 14.0, *)) {
        pk = [[UIDocumentPickerViewController alloc] initForExportingURLs:urls asCopy:YES];
    } else {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        pk = [[UIDocumentPickerViewController alloc] initWithURLs:urls inMode:UIDocumentPickerModeExportToService];
#pragma clang diagnostic pop
    }
    [top presentViewController:pk animated:YES completion:nil];
}

- (NSArray<NSString*>*)allFiles {
    NSMutableArray<NSString*>* a = [NSMutableArray array];
    for (NSDictionary* it in self.items) [a addObjectsFromArray:it[@"f"]];
    return a;
}

- (void)exportTapped:(UIButton*)b {
    if (b.tag < 0 || (NSUInteger)b.tag >= self.items.count) return;
    [self exportFiles:self.items[(NSUInteger)b.tag][@"f"]];
}
- (void)exportAllTapped { [self exportFiles:[self allFiles]]; }

- (void)shareTapped {
    if (g_state == 1) { [self toast:@"Wait until the dump finishes"]; return; }
    NSArray<NSURL*>* urls = [self urlsForFiles:[self allFiles]];
    if (!urls.count) { [self toast:@"Nothing to share yet"]; return; }
    UIViewController* top = topVC();
    if (!top) return;
    UIActivityViewController* avc = [[UIActivityViewController alloc] initWithActivityItems:urls applicationActivities:nil];
    avc.popoverPresentationController.sourceView = self.shareBtn;
    avc.popoverPresentationController.sourceRect = self.shareBtn.bounds;
    [top presentViewController:avc animated:YES completion:nil];
}

// ---------- 定时刷新 ----------
- (void)tick {
    UIWindow* w = keyWin();
    if (!w || !self.fab) return;
    if (self.fab.superview != w) {
        [w addSubview:self.panel];
        [w addSubview:self.fab];
    } else if (w.subviews.lastObject != self.fab) {
        [w bringSubviewToFront:self.panel];
        [w bringSubviewToFront:self.fab];
    }
    if (!CGSizeEqualToSize(w.bounds.size, self.lastSize)) {       // 旋转屏幕
        self.lastSize = w.bounds.size;
        CGSize ps = [self panelSizeFor:w];
        self.panel.bounds = CGRectMake(0, 0, ps.width, ps.height);
        [self clampPanel];
        UIEdgeInsets si = w.safeAreaInsets;
        CGFloat r = 35;
        self.fab.center = CGPointMake(MIN(MAX(self.fab.center.x, si.left + r), w.bounds.size.width - si.right - r),
                                      MIN(MAX(self.fab.center.y, si.top + r), w.bounds.size.height - si.bottom - r));
    }

    int st = g_state;
    UIColor* dc = st == 1 ? RGBA(1.0, 0.65, 0.15, 1)
                : st == 2 ? RGBA(0.25, 0.85, 0.45, 1)
                : st == 3 ? RGBA(1.0, 0.35, 0.35, 1) : UIColor.grayColor;
    self.fabDot.backgroundColor = dc;
    if (!self.isOpen) return;
    self.dot.backgroundColor = dc;

    NSString* status = nil; double prog = 0; unsigned ver = 0;
    @synchronized (g_lock) { status = g_status; prog = g_prog; ver = g_tailVer; }
    self.statusLbl.text = status;
    [self.progress setProgress:(float)prog animated:YES];

    self.chipVals[0].text = g_numEl ? [NSString stringWithFormat:@"%u", g_numEl] : @"–";
    self.chipVals[1].text = g_clsN  ? [NSString stringWithFormat:@"%d", g_clsN]  : @"–";
    self.chipVals[2].text = g_poolOK ? @"OK" : (g_pool ? @"found" : @"–");
    self.chipVals[3].text = g_objsOK ? @"OK" : (g_objs ? @"found" : @"–");

    if (ver != self.lastTailVer) {
        self.lastTailVer = ver;
        self.logView.text = tailText();
        if (!self.logView.isTracking && !self.logView.isDragging && !self.logView.isDecelerating)
            [self.logView scrollRangeToVisible:NSMakeRange(self.logView.text.length, 0)];
    }

    BOOL running = (st == 1);
    [self.runBtn setTitle:running ? @"Running…" : (st == 0 ? @"Run dump" : @"Run again")
                 forState:UIControlStateNormal];
    self.runBtn.enabled = !running;
    self.runBtn.alpha = running ? 0.5 : 1;
    BOOL anyFile = NO;
    for (NSUInteger i = 0; i < self.expBtns.count; i++) {
        unsigned long long total = 0;
        for (NSString* n in self.items[i][@"f"]) total += fileSize(n);
        UIButton* b = self.expBtns[i];
        NSString* t = self.items[i][@"t"];
        [b setTitle:(total ? [NSString stringWithFormat:@"%@ · %@", t, fmtSize(total)] : t)
           forState:UIControlStateNormal];
        b.enabled = (!running && total > 0);
        b.alpha = b.enabled ? 1 : 0.45;
        if (total) anyFile = YES;
    }
    self.allBtn.enabled = self.shareBtn.enabled = (!running && anyFile);
    self.allBtn.alpha = self.shareBtn.alpha = (self.allBtn.enabled ? 1 : 0.45);
}

@end

// ---------------------------------------------------------------- entry
__attribute__((constructor))
static void entry(void) {
    @autoreleasepool {
        g_lock = [NSObject new];
        g_tail = [NSMutableArray new];
        g_dir  = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,
                                                     NSUserDomainMask, YES).firstObject;
        g_path = pathFor(@"ue_dump.txt");
        L(@"dumper loaded -> %@", g_path);

        // 2 秒后挂出悬浮按钮, 6 秒后自动开始 dump (之后可在菜单里再点 Run)
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [[UEMenu shared] install]; });
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(6 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ startDump(); });
    }
}
