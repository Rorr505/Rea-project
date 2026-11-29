// dumper.mm — UE5 iOS GNames / GUObjectArray 定位 + 全量 dump
// 编译: GitHub Actions (macos-14, 真 iPhoneOS SDK)
// 注入: Feather / 轻松签+ / ESign → dylib 必须放成 Evolution.app/dumper.dylib
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach/mach.h>
#include <cstdint>
#include <unistd.h>
#include <cstring>
#include <cstdarg>
#include <cstdio>
#include <string>
#include <vector>
#include <unordered_map>
#include <algorithm>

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
static NSString* g_path = nil;
static NSMutableString* g_out = nil;
static FILE* g_fp = NULL;

// 状态 (UI 读取): 0=idle 1=working 2=done 3=failed
static NSString* g_status = @"Idle";
static int       g_state  = 0;
static void setStatus(int st, NSString* s) {
    dispatch_async(dispatch_get_main_queue(), ^{ g_state = st; g_status = s; });
}

static void L(NSString* fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString* s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    @synchronized (g_out) {
        if (g_fp) { fprintf(g_fp, "%s\n", s.UTF8String); fflush(g_fp); }
        if (g_out) { [g_out appendString:s]; [g_out appendString:@"\n"]; }
    }
    NSLog(@"[UED] %@", s);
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

static void probeNames(const std::vector<Region>& rs) {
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
static bool findObjectsLoose(const std::vector<Region>& rs);   // fwd decl (defined later)

static void doDump(void) {
    L(@"==== UE5 iOS DUMP  base=%p  segs=%zu ====", (void*)g_base, g_segs.size());
    for (auto& s : g_segs)
        L(@"  %p - %p  (%.1f MB)", (void*)s.first, (void*)s.second,
          (double)(s.second - s.first) / 1048576.0);

    setStatus(1, @"Locating GNames…");
    g_poolOK = (g_pool != 0) || findPool(true);
    L(@"GNames(Blocks[]) = %p  %@", (void*)g_pool, g_poolOK ? @"OK" : @"NOT FOUND");
    if (!g_poolOK) return;

    setStatus(1, @"Locating GUObjectArray…");
    g_objsOK = findArray();
    if (!g_objsOK) {
        g_objsOK = findObjectsLoose(rwRegions());
        if (g_objsOK) L(@"GUObjectArray: vtable-verified fallback hit");
    }
    L(@"GUObjectArray = %p  ObjObjects=%p  Num=%u Max=%u Chunks=%u stride=0x%llx  %@",
      (void*)g_uarr, (void*)g_objs, g_numEl, g_maxEl, g_numCh, g_stride,
      g_objsOK ? @"OK" : @"NOT FOUND");
    if (!g_objsOK) return;

    L(@"---- OBJECTS ----");
    setStatus(1, @"Dumping objects…");
    Obj o;
    for (uint32_t i = 0; i < g_numEl; i++) {
        if (!objAt(i, o)) continue;
        clsName(o);
        g_objN++;
        if ((g_objN & 2047) == 0)
            setStatus(1, [NSString stringWithFormat:@"Dumping objects… %d / %u", g_objN, g_numEl]);
        if (g_objN <= 20000)
            L(@"[%06u] %p  %-42s %s", i, (void*)o.addr,
              o.cname.c_str(), o.name.c_str());
    }
    L(@"objects = %d", g_objN);

    L(@"---- CLASSES ----");
    setStatus(1, @"Dumping classes…");
    for (uint32_t i = 0; i < g_numEl; i++) {
        if (!objAt(i, o)) continue;
        clsName(o);
        if (o.cname != "Class" && o.cname != "BlueprintGeneratedClass" &&
            o.cname != "WidgetBlueprintGeneratedClass") continue;
        g_clsN++;
        if ((g_clsN & 63) == 0)
            setStatus(1, [NSString stringWithFormat:@"Dumping classes… %d", g_clsN]);
        L(@"class %s {", o.name.c_str());
        dumpMembers(o.addr);
        L(@"}");
    }
    L(@"classes = %d", g_clsN);

    L(@"---- OFFSETS ----");
    L(@"UObject  vtable 0x00 flags 0x08 idx 0x0C class 0x10 name 0x18 outer 0x20 sz 0x28");
    L(@"UStruct  super 0x30 children 0x38 childProps 0x40 propsSize 0x48");
    L(@"FNamePool Blocks[] = base+0x%llx (curBlock = Blocks-8, cursor = Blocks-4)", (unsigned long long)(g_pool - g_base));
    L(@"FUObjectArray ObjObjects 0x10 ItemStride 0x%llx", g_stride);
    L(@"DONE");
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
        for (uintptr_t scan = rs[0].s; scan < rs.back().e; ) { (void)scan; break; }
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

// ---------------------------------------------------------------- seg dump (ued_data.bin)
static NSString* g_dataPath = nil;

static NSString* docDir(void) {
    return NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,
                                               NSUserDomainMask, YES).firstObject;
}

// 流式写出所有可写段 -> Documents/ued_data.bin (+ ued_data.meta.txt)
static void dumpDataSeg(void) {
    NSString* doc = docDir();
    NSString* out = [doc stringByAppendingPathComponent:@"ued_data.bin"];
    g_dataPath = out;
    FILE* f = fopen(out.UTF8String, "wb");
    if (!f) { L(@"dumpDataSeg: cannot open %@", out); return; }

    NSMutableString* meta = [NSMutableString string];
    [meta appendFormat:@"base=0x%lx\n", (unsigned long)g_base];

    const size_t CH = 1u << 20, PG = 0x4000;
    std::vector<uint8_t> buf(CH);
    size_t total = 0;
    for (auto& sg : g_segs) {
        size_t sz = (size_t)(sg.second - sg.first);
        if (sz < 0x1000 || sz > ((size_t)512 << 20)) continue;
        [meta appendFormat:@"seg 0x%lx +0x%zx (file off 0x%lx)\n",
            (unsigned long)sg.first, sz, (unsigned long)ftell(f)];
        size_t off = 0;
        while (off < sz) {
            size_t chunk = std::min<size_t>(CH, sz - off);
            vm_size_t got = 0;
            kern_return_t kr = vm_read_overwrite(mach_task_self(),
                (vm_address_t)(sg.first + off), (vm_size_t)chunk,
                (vm_address_t)buf.data(), &got);
            if (kr != KERN_SUCCESS || got != chunk) {
                // 某页不可读: 逐页重试, 读不了的补 0, 保证偏移不乱
                for (size_t p = 0; p < chunk; p += PG) {
                    size_t n = std::min<size_t>(PG, chunk - p);
                    vm_size_t g2 = 0;
                    if (vm_read_overwrite(mach_task_self(),
                            (vm_address_t)(sg.first + off + p), (vm_size_t)n,
                            (vm_address_t)(buf.data() + p), &g2) != KERN_SUCCESS || g2 != n)
                        memset(buf.data() + p, 0, n);
                }
            }
            fwrite(buf.data(), 1, chunk, f);
            off += chunk; total += chunk;
            setStatus(1, [NSString stringWithFormat:@"Writing ued_data.bin… %.1f MB",
                          (double)total / 1048576.0]);
        }
    }
    fclose(f);
    [meta appendFormat:@"total=0x%zx\n", total];
    [meta writeToFile:[doc stringByAppendingPathComponent:@"ued_data.meta.txt"]
           atomically:YES encoding:NSUTF8StringEncoding error:nil];
    L(@"dumped __DATA segs (%.1f MB) -> %@", (double)total / 1048576.0, out);
}

// ---------------------------------------------------------------- UI (小悬浮窗, 可开关, 带状态)
static UIWindow* keyWin(void) {
    for (UIScene* sc in UIApplication.sharedApplication.connectedScenes)
        if ([sc isKindOfClass:UIWindowScene.class])
            for (UIWindow* w in ((UIWindowScene*)sc).windows)
                if (w.isKeyWindow) return w;
    return UIApplication.sharedApplication.windows.firstObject;
}

static UIViewController* topVC(void) {
    UIViewController* v = keyWin().rootViewController;
    while (v.presentedViewController) v = v.presentedViewController;
    return v;
}

static UIColor* kAccent(void) { return [UIColor colorWithRed:1.0 green:0.55 blue:0.1 alpha:1]; }

@interface UEDUI : NSObject
@property (nonatomic, strong) UIView* bubble;
@property (nonatomic, strong) UIView* bubbleDot;
@property (nonatomic, strong) UIView* card;
@property (nonatomic, strong) UIView* dot;
@property (nonatomic, strong) UILabel* statusLbl;
@property (nonatomic, strong) UIActivityIndicatorView* spin;
@property (nonatomic, strong) UITextView* logTV;
@property (nonatomic, strong) NSTimer* timer;
@property (nonatomic, copy) NSString* lastLog;
+ (instancetype)shared;
- (BOOL)install;
@end

@implementation UEDUI

+ (instancetype)shared {
    static UEDUI* s; static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [UEDUI new]; });
    return s;
}

- (UIButton*)btn:(NSString*)title frame:(CGRect)fr action:(SEL)sel filled:(BOOL)filled {
    UIButton* b = [UIButton buttonWithType:UIButtonTypeSystem];
    b.frame = fr;
    b.layer.cornerRadius = 10;
    b.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    [b setTitle:title forState:UIControlStateNormal];
    if (filled) {
        b.backgroundColor = kAccent();
        [b setTitleColor:UIColor.blackColor forState:UIControlStateNormal];
    } else {
        b.backgroundColor = [UIColor colorWithWhite:0.2 alpha:1];
        [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    }
    [b addTarget:self action:sel forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (BOOL)install {
    if (self.bubble) return YES;
    UIWindow* w = keyWin();
    if (!w) return NO;

    CGRect sb = w.bounds;
    UIEdgeInsets si = w.safeAreaInsets;
    CGFloat cw = MIN(sb.size.width - 32, 330), ch = 340;

    // ---- 悬浮按钮
    UIView* b = [[UIView alloc] initWithFrame:CGRectMake(sb.size.width - 62, si.top + 70, 46, 46)];
    b.backgroundColor = [UIColor colorWithWhite:0.07 alpha:0.92];
    b.layer.cornerRadius = 23;
    b.layer.borderWidth = 1.5;
    b.layer.borderColor = kAccent().CGColor;
    UILabel* t = [[UILabel alloc] initWithFrame:b.bounds];
    t.text = @"UE"; t.textAlignment = NSTextAlignmentCenter;
    t.textColor = kAccent();
    t.font = [UIFont systemFontOfSize:15 weight:UIFontWeightHeavy];
    [b addSubview:t];
    UIView* bd = [[UIView alloc] initWithFrame:CGRectMake(32, 2, 12, 12)];
    bd.layer.cornerRadius = 6; bd.layer.borderWidth = 1.5;
    bd.layer.borderColor = [UIColor colorWithWhite:0.07 alpha:1].CGColor;
    bd.backgroundColor = kAccent();
    [b addSubview:bd];
    [b addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(toggle)]];
    [b addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(pan:)]];

    // ---- 小卡片 (不全屏)
    UIView* c = [[UIView alloc] initWithFrame:CGRectMake((sb.size.width - cw) / 2, si.top + 60, cw, ch)];
    c.backgroundColor = [UIColor colorWithWhite:0.07 alpha:0.96];
    c.layer.cornerRadius = 18;
    c.layer.borderWidth = 1;
    c.layer.borderColor = [kAccent() colorWithAlphaComponent:0.6].CGColor;
    c.clipsToBounds = YES;

    UILabel* title = [[UILabel alloc] initWithFrame:CGRectMake(16, 12, cw - 70, 24)];
    title.text = @"UE Dumper";
    title.textColor = UIColor.whiteColor;
    title.font = [UIFont systemFontOfSize:17 weight:UIFontWeightBold];
    [c addSubview:title];

    UIButton* x = [UIButton buttonWithType:UIButtonTypeSystem];
    x.frame = CGRectMake(cw - 46, 8, 38, 32);
    [x setTitle:@"✕" forState:UIControlStateNormal];
    [x setTitleColor:[UIColor colorWithWhite:0.7 alpha:1] forState:UIControlStateNormal];
    x.titleLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    [x addTarget:self action:@selector(toggle) forControlEvents:UIControlEventTouchUpInside];
    [c addSubview:x];

    // 状态行
    UIView* pill = [[UIView alloc] initWithFrame:CGRectMake(12, 46, cw - 24, 50)];
    pill.backgroundColor = [UIColor colorWithWhite:0.14 alpha:1];
    pill.layer.cornerRadius = 12;
    [c addSubview:pill];

    UIView* d = [[UIView alloc] initWithFrame:CGRectMake(12, 19, 12, 12)];
    d.layer.cornerRadius = 6; d.backgroundColor = kAccent();
    [pill addSubview:d];
    UIActivityIndicatorView* sp = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    sp.color = kAccent();
    sp.center = CGPointMake(pill.bounds.size.width - 24, 25);
    sp.hidesWhenStopped = YES;
    [pill addSubview:sp];
    UILabel* st = [[UILabel alloc] initWithFrame:CGRectMake(34, 4, pill.bounds.size.width - 70, 42)];
    st.numberOfLines = 2;
    st.textColor = UIColor.whiteColor;
    st.font = [UIFont systemFontOfSize:13 weight:UIFontWeightMedium];
    st.text = @"Idle";
    [pill addSubview:st];

    // 日志
    UITextView* tv = [[UITextView alloc] initWithFrame:CGRectMake(12, 104, cw - 24, ch - 104 - 58)];
    tv.backgroundColor = [UIColor colorWithWhite:0.02 alpha:1];
    tv.textColor = [UIColor colorWithRed:0.3 green:1 blue:0.4 alpha:1];
    tv.font = [UIFont fontWithName:@"Menlo" size:9];
    tv.editable = NO;
    tv.layer.cornerRadius = 10;
    [c addSubview:tv];

    // 按钮
    CGFloat bw = (cw - 36) / 2;
    [c addSubview:[self btn:@"Share dump" frame:CGRectMake(12, ch - 48, bw, 38)
                     action:@selector(shareDump) filled:YES]];
    [c addSubview:[self btn:@"Share ued_data.bin" frame:CGRectMake(24 + bw, ch - 48, bw, 38)
                     action:@selector(shareData) filled:NO]];

    self.bubble = b; self.bubbleDot = bd; self.card = c;
    self.dot = d; self.statusLbl = st; self.spin = sp; self.logTV = tv;
    [w addSubview:c];
    [w addSubview:b];

    self.timer = [NSTimer scheduledTimerWithTimeInterval:0.4 target:self
                                                selector:@selector(tick) userInfo:nil repeats:YES];
    [self tick];
    return YES;
}

- (void)tick {
    UIWindow* w = self.bubble.superview;
    if (w) { [w bringSubviewToFront:self.card]; [w bringSubviewToFront:self.bubble]; }

    UIColor* col;
    switch (g_state) {
        case 1:  col = kAccent(); break;                                           // working
        case 2:  col = [UIColor colorWithRed:0.2 green:0.85 blue:0.4 alpha:1]; break; // done
        case 3:  col = [UIColor colorWithRed:1 green:0.3 blue:0.3 alpha:1]; break;    // failed
        default: col = [UIColor grayColor]; break;
    }
    self.dot.backgroundColor = col;
    self.bubbleDot.backgroundColor = col;
    self.statusLbl.text = g_status ?: @"Idle";
    if (g_state == 1) { if (!self.spin.isAnimating) [self.spin startAnimating]; }
    else [self.spin stopAnimating];

    if (self.card.hidden) return;
    NSString* tail = @"";
    @synchronized (g_out) {
        NSUInteger n = g_out.length;
        tail = [g_out substringFromIndex:n > 3000 ? n - 3000 : 0];
    }
    if (![tail isEqualToString:self.lastLog]) {
        self.lastLog = tail;
        self.logTV.text = tail;
        if (tail.length) [self.logTV scrollRangeToVisible:NSMakeRange(tail.length - 1, 1)];
    }
}

- (void)toggle {
    self.card.hidden = !self.card.hidden;
    [self tick];
}

- (void)pan:(UIPanGestureRecognizer*)g {
    UIView* v = g.view;
    CGPoint tr = [g translationInView:v.superview];
    v.center = CGPointMake(v.center.x + tr.x, v.center.y + tr.y);
    [g setTranslation:CGPointZero inView:v.superview];
}

- (void)alert:(NSString*)msg {
    UIAlertController* a = [UIAlertController alertControllerWithTitle:@"UE Dumper"
        message:msg preferredStyle:UIAlertControllerStyleAlert];
    [a addAction:[UIAlertAction actionWithTitle:@"OK" style:UIAlertActionStyleDefault handler:nil]];
    [topVC() presentViewController:a animated:YES completion:nil];
}

- (void)shareFile:(NSString*)path {
    if (!path.length || ![NSFileManager.defaultManager fileExistsAtPath:path]) {
        [self alert:@"File not found yet."]; return;
    }
    UIActivityViewController* avc = [[UIActivityViewController alloc]
        initWithActivityItems:@[[NSURL fileURLWithPath:path]] applicationActivities:nil];
    avc.popoverPresentationController.sourceView = self.card;
    avc.popoverPresentationController.sourceRect = self.card.bounds;
    [topVC() presentViewController:avc animated:YES completion:nil];
}

- (void)shareDump { [self shareFile:g_path]; }

- (void)shareData {
    if (g_state == 1) { [self alert:@"Still working. Share after the status shows Done."]; return; }
    BOOL have = g_dataPath && [NSFileManager.defaultManager fileExistsAtPath:g_dataPath];
    if (have) { [self shareFile:g_dataPath]; return; }
    // 还没生成 -> 现在生成再分享
    setStatus(1, @"Writing ued_data.bin…");
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if (g_segs.empty()) collectSegs();
        dumpDataSeg();
        setStatus(2, @"ued_data.bin ready");
        dispatch_async(dispatch_get_main_queue(), ^{ [self shareFile:g_dataPath]; });
    });
}
@end

static void installUI(int n) {
    if ([[UEDUI shared] install]) return;
    if (n > 60) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{ installUI(n + 1); });
}

// ---------------------------------------------------------------- entry
// 返回 true = 完成; false = 需要 10s 后重试
static bool runDumpOnce(void) {
    static int tries = 0;
    @autoreleasepool {
        setStatus(1, @"Scanning image segments…");
        collectSegs();
        if (!g_pool && tries < 6) {
            setStatus(1, [NSString stringWithFormat:@"Locating GNames (try %d/6)…", tries + 1]);
            bool ok = probeHotPool();                // 先用静态热点直击
            if (!ok) ok = findPool(tries >= 1);      // 再退回扫描
            if (!ok) {
                // 结构特征兜底: 不依赖 "None" 字符串
                std::vector<Region> dr;
                for (auto& sg : g_segs) dr.push_back({sg.first, sg.second});
                ok = findPoolLoose(dr, 4, "pool-data");
                if (!ok) ok = findPoolLoose(rwRegions(), 4, "pool-heap");
                if (!ok) scanForNone();
            }
            if (!ok) {
                tries++;
                L(@"FNamePool not ready, retry %d/6 in 10s", tries);
                setStatus(1, [NSString stringWithFormat:@"GNames not ready, retry %d/6 in 10s…", tries]);
                return false;
            }
        }
        if (!g_pool && tries >= 6) {
            setStatus(1, @"Deep scan for FName 'None'…");
            L(@"GNames locate failed %d times -> global None scan + dump __DATA", tries);
            scanNoneGlobal();
        }
        @try { doDump(); } @catch (NSException* e) { L(@"EXCEPTION: %@", e); }

        // 无论成败都导出 ued_data.bin
        setStatus(1, @"Writing ued_data.bin…");
        @try { dumpDataSeg(); } @catch (NSException* e) { L(@"EXCEPTION(dumpDataSeg): %@", e); }

        if (g_fp) { fclose(g_fp); g_fp = NULL; }

        double mb = 0;
        if (g_dataPath) {
            NSDictionary* at = [NSFileManager.defaultManager attributesOfItemAtPath:g_dataPath error:nil];
            mb = [at[NSFileSize] doubleValue] / 1048576.0;
        }
        bool good = g_poolOK && g_objsOK;
        setStatus(good ? 2 : 3, [NSString stringWithFormat:
            @"%@ objects=%d classes=%d | GNames %@ | GObjects %@ | ued_data.bin %.1f MB",
            good ? @"Done —" : @"Finished with errors —",
            g_objN, g_clsN, g_poolOK ? @"OK" : @"FAIL", g_objsOK ? @"OK" : @"FAIL", mb]);
    }
    return true;
}

static void workerMain(void) {
    @autoreleasepool {
        setStatus(1, @"Waiting for game to load (6s)…");
        sleep(6);
    }
    while (!runDumpOnce()) sleep(10);
}

__attribute__((constructor))
static void entry(void) {
    @autoreleasepool {
        g_out = [NSMutableString new];
        g_path = [docDir() stringByAppendingPathComponent:@"ue_dump.txt"];
        g_fp = fopen(g_path.UTF8String, "w");
        L(@"dumper loaded -> %@", g_path);
        setStatus(1, @"Loaded, starting…");

        dispatch_async(dispatch_get_main_queue(), ^{ installUI(0); });

        NSThread* th = [[NSThread alloc] initWithBlock:^{ workerMain(); }];
        th.stackSize = 8u << 20;           // 大栈, 避免深递归
        th.qualityOfService = NSQualityOfServiceUserInitiated;
        [th start];
    }
}
#include "xref_pool.inc"
