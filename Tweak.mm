// dumper.mm — UE5 iOS Dumper v7 (chunk = k2 ^ ror(enc ^ k1, 62); item stride/offset auto-detect)
// v9: เพิ่ม diag log โครงสร้าง name block (printable run + header)
// v6: แก้ scoreItems (false positive -> Object* = 0x108000000 ทุกตัว), หา FNamePool ด้วยโครงสร้าง Blocks[] (ไม่พึ่ง string 'ByteProperty'),
//     fallback สแกน heap หา UObject, log ดิบของ item / block0 ไว้ตรวจ
// (based on v2)
// - หา GUObjectArray อัตโนมัติใน __DATA (ไม่ hard-code offset ของ array)
// - ถอดรหัส chunk: ปกติ -> คีย์ XOR ที่รู้ -> (fallback) โหวตหาคีย์เอง
// - หา FNamePool (GNames) แล้วแปลงชื่อ: ออก Class / Outer.Name เต็ม ๆ
// - เมนูลอย: ปุ่มลากได้ + แผงลากได้ + เปิด/ปิดแบบ animation ไม่บังเกม
// - ส่งออกหลายไฟล์ไปแอป Files (document picker) + แชร์
//
// Build: -std=gnu++17 -fobjc-arc   (Foundation, UIKit)

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach/mach.h>
#include <sys/mman.h>
#include <string.h>
#include <string>
#include <vector>
#include <unordered_map>
#include <algorithm>
#include <atomic>
#include <functional>

// =====================================================================
//  CONFIG — เฉพาะเกม/บิลด์นี้ (แก้ตรงนี้ถ้าเกมอัปเดต)
// =====================================================================
// คีย์ XOR ที่ใช้ถอดรหัส chunk pointer (static address ตาม IDA/Ghidra base 0x100000000)
// ตั้งเป็น 0 ถ้าไม่ต้องการใช้ (จะไปใช้ auto-recover แทน)
static const uintptr_t kKey1Static = 0x1062aeee8;
static const uintptr_t kKey2Static = 0x1062aeee0;
// UObjectBase layout
static const uint32_t kOffIndex = 0xC;
static const uint32_t kOffClass = 0x10;
static const uint32_t kOffName  = 0x18;   // FName: ComparisonIndex(+0) Number(+4)
static const uint32_t kOffOuter = 0x20;

// =====================================================================
//  STATE
// =====================================================================
static intptr_t  g_slide = 0;
static uintptr_t g_base = 0, g_imgLo = 0, g_imgHi = 0;
static NSMutableString* g_log = nil;
static NSObject* g_lock = nil;
static FILE* g_logfp = NULL;
static NSString* g_docs = nil;
static std::atomic<bool> g_cancel(false), g_running(false), g_finished(false);
static NSString* g_stage = @"พร้อม";
static volatile double g_frac = 0;
static CFAbsoluteTime g_stageT0 = 0, g_runT0 = 0, g_runDur = 0;
static uint8_t* g_sbuf = NULL;
static size_t g_sbufN = 0;
static double g_wDone = 0, g_wTotal = 0;

static void L(NSString* fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString* s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    if (g_logfp) { fprintf(g_logfp, "%s\n", s.UTF8String); fflush(g_logfp); }
    if (g_lock && g_log) {
        @synchronized(g_lock) {
            [g_log appendString:s]; [g_log appendString:@"\n"];
            if (g_log.length > 200000) [g_log deleteCharactersInRange:NSMakeRange(0, g_log.length - 120000)];
        }
    }
}
static NSString* logSnapshot(void) {
    if (!g_lock || !g_log) return @"";
    @synchronized(g_lock) { return [g_log copy]; }
}
static void stageBegin(NSString* name) {
    @synchronized([NSNull null]) { g_stage = [name copy]; g_frac = 0; g_stageT0 = CFAbsoluteTimeGetCurrent(); }
}
static void stageProg(double f) { g_frac = f < 0 ? 0 : (f > 1 ? 1 : f); }

// =====================================================================
//  MEMORY HELPERS
// =====================================================================
static inline bool sr(uintptr_t a, void* d, size_t n) {
    if (!a || a < 0x100000000ULL || (a >> 48) != 0) return false;
    vm_size_t got = 0;
    return vm_read_overwrite(mach_task_self(), (vm_address_t)a, (vm_size_t)n,
                             (vm_address_t)d, &got) == KERN_SUCCESS && got == (vm_size_t)n;
}
template <class T> static inline bool rd(uintptr_t a, T& v) { return sr(a, &v, sizeof(T)); }
static inline bool isHeap(uint64_t v) { return v > 0x100000000ULL && (v >> 48) == 0 && (v & 7) == 0; }

static double totalRW(void) {
    double t = 0; vm_address_t a = 0;
    while (true) {
        vm_size_t sz = 0; vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t c = VM_REGION_BASIC_INFO_COUNT_64; mach_port_t o;
        if (vm_region_64(mach_task_self(), &a, &sz, VM_REGION_BASIC_INFO_64,
                         (vm_region_info_t)&info, &c, &o) != KERN_SUCCESS) break;
        if ((info.protection & VM_PROT_READ) && (info.protection & VM_PROT_WRITE) &&
            sz >= 0x1000 && sz <= (vm_size_t)0x40000000) t += sz;
        a += sz;
    }
    return t;
}

static void ensureScanBuf(void) {
    if (g_sbuf) return;
    g_sbufN = (4u << 20) + 0x1000;
    void* p = mmap(NULL, g_sbufN, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
    g_sbuf = (p == MAP_FAILED) ? NULL : (uint8_t*)p;
}

// fn(addr, buf, n, lim): สแกนตำแหน่ง i < lim เท่านั้น (ส่วนที่เหลือ = overlap กันโครงสร้างคาบเกี่ยว)
typedef std::function<void(uintptr_t, const uint8_t*, size_t, size_t)> ScanFn;

static void walkRange(uintptr_t lo, uintptr_t hi, size_t overlap, const ScanFn& fn) {
    ensureScanBuf();
    if (!g_sbuf) return;
    const uintptr_t STEP = 4u << 20;
    uintptr_t bLo = (uintptr_t)g_sbuf, bHi = bLo + g_sbufN;
    for (uintptr_t a = lo; a < hi && !g_cancel; a += STEP) {
        size_t span = (size_t)std::min<uintptr_t>(STEP, hi - a);
        size_t n = (size_t)std::min<uintptr_t>(span + overlap, hi - a);
        g_wDone += span;
        if (g_wTotal > 0) stageProg(g_wDone / g_wTotal);
        if (a < bHi && a + n > bLo) continue;                  // ไม่สแกน buffer ของตัวเอง
        vm_size_t got = 0;
        kern_return_t kr = vm_read_overwrite(mach_task_self(), (vm_address_t)a, n, (vm_address_t)g_sbuf, &got);
        if (kr != KERN_SUCCESS && n > span) {
            n = span; got = 0;
            kr = vm_read_overwrite(mach_task_self(), (vm_address_t)a, n, (vm_address_t)g_sbuf, &got);
        }
        if (kr != KERN_SUCCESS) continue;
        size_t g = (size_t)got;
        fn(a, g_sbuf, g, std::min(span, g));
    }
}

static void walkRW(size_t overlap, const ScanFn& fn) {
    g_wTotal = totalRW(); g_wDone = 0;
    vm_address_t addr = 0;
    while (!g_cancel) {
        vm_size_t size = 0; vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64; mach_port_t obj;
        if (vm_region_64(mach_task_self(), &addr, &size, VM_REGION_BASIC_INFO_64,
                         (vm_region_info_t)&info, &cnt, &obj) != KERN_SUCCESS) break;
        bool rw = (info.protection & VM_PROT_READ) && (info.protection & VM_PROT_WRITE);
        if (rw && size >= 0x1000 && size <= (vm_size_t)0x40000000)
            walkRange((uintptr_t)addr, (uintptr_t)addr + size, overlap, fn);
        addr += size;
    }
}

static void imageRange(void) {
    const struct mach_header_64* mh = (const struct mach_header_64*)_dyld_get_image_header(0);
    g_imgLo = (uintptr_t)-1; g_imgHi = 0;
    const uint8_t* p = (const uint8_t*)(mh + 1);
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command* lc = (const struct load_command*)p;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64* sg = (const struct segment_command_64*)lc;
            if (sg->vmsize && strcmp(sg->segname, "__PAGEZERO") != 0) {
                uintptr_t a = (uintptr_t)(sg->vmaddr + g_slide), b = a + (uintptr_t)sg->vmsize;
                if (a < g_imgLo) g_imgLo = a;
                if (b > g_imgHi) g_imgHi = b;
            }
        }
        p += lc->cmdsize;
    }
}

typedef std::pair<uintptr_t, uintptr_t> Range;
static void dataSegments(std::vector<Range>& v) {
    const struct mach_header_64* mh = (const struct mach_header_64*)_dyld_get_image_header(0);
    const uint8_t* p = (const uint8_t*)(mh + 1);
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command* lc = (const struct load_command*)p;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64* sg = (const struct segment_command_64*)lc;
            if (strcmp(sg->segname, "__DATA") == 0 || strcmp(sg->segname, "__DATA_DIRTY") == 0) {
                uintptr_t a = (uintptr_t)(sg->vmaddr + g_slide);
                v.push_back(Range(a, a + (uintptr_t)sg->vmsize));
            }
        }
        p += lc->cmdsize;
    }
}

// =====================================================================
//  1) GUObjectArray
// =====================================================================
struct GUA { uintptr_t addr = 0, objs = 0; uint32_t max = 0, num = 0, maxCh = 0, numCh = 0; };

static bool findGUObjectArray(GUA& out) {
    stageBegin(@"หา GUObjectArray");
    std::vector<Range> segs; dataSegments(segs);
    if (segs.empty()) { L(@"!! ไม่เจอ __DATA"); return false; }
    g_wDone = 0; g_wTotal = 0;
    for (auto& s : segs) g_wTotal += (double)(s.second - s.first);
    int hits = 0;
    for (auto& s : segs) {
        L(@"__DATA %p - %p (%.1f MB)", (void*)s.first, (void*)s.second, (double)(s.second - s.first) / 1048576.0);
        walkRange(s.first, s.second, 0x40, [&](uintptr_t a, const uint8_t* b, size_t n, size_t lim) {
            for (size_t off = 0; off < lim && off + 0x38 <= n; off += 8) {
                uintptr_t objs = *(const uintptr_t*)(b + off + 0x10);
                if (!isHeap(objs)) continue;
                uint32_t mx = *(const uint32_t*)(b + off + 0x20);
                uint32_t nm = *(const uint32_t*)(b + off + 0x24);
                uint32_t mc = *(const uint32_t*)(b + off + 0x28);
                uint32_t nc = *(const uint32_t*)(b + off + 0x2C);
                if (nm < 5000 || nm > 4000000) continue;
                if (mx < nm || mx > 4000000 || (mx % 0x10000)) continue;
                if (mc != mx / 0x10000) continue;
                if (nc != (nm + 0xFFFF) / 0x10000) continue;
                hits++;
                L(@"HIT __DATA+0x%lx  Objs=%p Max=%u Num=%u MaxCh=%u NumCh=%u",
                  (unsigned long)(a + off - g_base), (void*)objs, mx, nm, mc, nc);
                if (!out.addr) { out.addr = a + off; out.objs = objs; out.max = mx; out.num = nm; out.maxCh = mc; out.numCh = nc; }
            }
        });
    }
    L(@"candidates = %d", hits);
    if (!out.addr) { L(@"!! GUObjectArray not found"); return false; }
    return true;
}

// ---- ถอดรหัส chunk / object pointer ----
// ยืนยันจากโค้ดเกมจริง (xref ของ GUObjectArray):
//   x = Objs[chunk]; x ^= *(k1@static 0x1062aeee8); x = *(k2@static 0x1062aeee0) ^ ROR64(x, 62)
// และ FUObjectItem ในบิลด์นี้ stride = 0x28 (smaddl ..., #0x28)
enum { DM_PLAIN = 0, DM_XOR2, DM_ROR62 };
static inline uint64_t ror64(uint64_t x, int n) { n &= 63; return n ? (x >> n) | (x << (64 - n)) : x; }
static bool readKeys(uint64_t& k1, uint64_t& k2) {
    k1 = k2 = 0;
    if (!kKey1Static || !kKey2Static) return false;
    return rd((uintptr_t)(kKey1Static + (uintptr_t)g_slide), k1) &&
           rd((uintptr_t)(kKey2Static + (uintptr_t)g_slide), k2);
}
static inline uint64_t decodeWith(int mode, uint64_t e, uint64_t k1, uint64_t k2) {
    switch (mode) {
        case DM_XOR2:  return e ^ k1 ^ k2;
        case DM_ROR62: return k2 ^ ror64(e ^ k1, 62);
        default:       return e;
    }
}
static const char* modeName(int m) { return m == DM_ROR62 ? "k2^ror(e^k1,62)" : m == DM_XOR2 ? "e^k1^k2" : "plain"; }
static int g_chunkMode = DM_PLAIN;

// ---- ถอดรหัส Object* ใน FUObjectItem (รูปแบบทั่วไป) ----
// kind0: e^A   kind1: e-A   kind2: A-e   kind3: ror(e^A, n)^B
struct Xf { int kind = 0; int n = 0; uint64_t A = 0, B = 0; };
static inline uint64_t xfApply(const Xf& x, uint64_t e) {
    switch (x.kind) {
        case 1: return e - x.A;
        case 2: return x.A - e;
        case 3: return ror64(e ^ x.A, x.n) ^ x.B;
        default: return e ^ x.A;
    }
}
static NSString* xfName(const Xf& x) {
    switch (x.kind) {
        case 1: return [NSString stringWithFormat:@"e-0x%llx", (unsigned long long)x.A];
        case 2: return [NSString stringWithFormat:@"0x%llx-e", (unsigned long long)x.A];
        case 3: return [NSString stringWithFormat:@"ror(e^0x%llx,%d)^0x%llx", (unsigned long long)x.A, x.n, (unsigned long long)x.B];
        default: return x.A ? [NSString stringWithFormat:@"e^0x%llx", (unsigned long long)x.A] : @"plain";
    }
}
struct ItemLayout { uint64_t stride = 0x18; uint32_t off = 0; Xf xf; int score = -1; };
static ItemLayout g_item;
static bool g_itemOK = false;

static int scoreItems(const uint8_t* b, uint64_t st, uint32_t off, const Xf& xf, int N) {
    int sc = 0;
    for (int k = 1; k < N; k++) {
        uint64_t e = *(const uint64_t*)(b + (size_t)k * st + off);
        if (!e) continue;
        uint64_t o = xfApply(xf, e);
        if (!isHeap(o)) continue;
        uint8_t h[0x14];
        if (!sr((uintptr_t)o, h, sizeof h)) continue;
        uintptr_t vt = *(uintptr_t*)h;
        if (vt < g_imgLo || vt >= g_imgHi) continue;
        // v6: นับเฉพาะ item ที่ Index (+0xC) ตรงกับลำดับจริง — กัน false positive ที่ decode ได้ pointer ซ้ำ ๆ ใน image
        if (*(uint32_t*)(h + kOffIndex) == (uint32_t)k) sc += 1;
    }
    return sc;
}

static void detectItemLayout(uintptr_t c0, uint32_t num) {
    uint64_t k1 = 0, k2 = 0; bool haveKeys = readKeys(k1, k2);
    const uint64_t strides[] = {0x28, 0x18, 0x20, 0x10, 0x30, 0x38, 0x40};
    // ---- raw dump ให้ตรวจเอง ----
    {
        std::vector<uint8_t> r(0x28 * 12);
        if (sr(c0, r.data(), r.size())) {
            L(@"raw items @%p (stride 0x28 x12):", (void*)c0);
            for (int k = 0; k < 12; k++) {
                NSMutableString* hx = [NSMutableString string];
                for (int j = 0; j < 0x28; j++) [hx appendFormat:@"%02x%s", r[k * 0x28 + j], (j % 8 == 7) ? " " : ""];
                L(@"  [%2d] %@", k, hx);
            }
        }
    }
    ItemLayout best;
    // ---- A) ตระกูล ror(e^A,n)^B โดย A,B ∈ {0,k1,k2,k1^k2} ----
    {
        const int N = 64;
        std::vector<uint8_t> b(0x40 * N);
        uint64_t keys[4] = {0, k1, k2, k1 ^ k2};
        int na = haveKeys ? 4 : 1;
        for (uint64_t st : strides) {
            if (!sr(c0, b.data(), (size_t)(st * N))) continue;
            for (uint32_t off = 0; off + 8 <= st; off += 8)
                for (int ai = 0; ai < na; ai++) for (int bi = 0; bi < na; bi++) for (int n = 0; n < 64; n++) {
                    if (!haveKeys && n) break;
                    Xf xf; xf.kind = 3; xf.n = n; xf.A = keys[ai]; xf.B = keys[bi];
                    int sc = scoreItems(b.data(), st, off, xf, N);
                    if (sc >= 8) L(@"  cand A: stride=0x%llx off=+0x%x %@ score=%d", (unsigned long long)st, off, xfName(xf), sc);
                    if (sc > best.score) { best.stride = st; best.off = off; best.xf = xf; best.score = sc; }
                }
        }
    }
    // ---- B) v7: stride 0x28, Object* @ +8, obj = ror(e,48) ^ K  (หา K จาก object จริงใน heap แล้ว verify ด้วยการอ่านตรง) ----
    if (best.score < 8) {
        L(@"stage B (v7): หา K ของ item  obj = ror(e,48)^K");
        stageBegin(@"สแกน heap หา object จริง");
        std::unordered_map<uint32_t, std::vector<uintptr_t>> S;
        walkRW(0x40, [&](uintptr_t a, const uint8_t* b, size_t n, size_t lim) {
            for (size_t off = 0; off < lim && off + 0x28 <= n; off += 8) {
                if ((a + off) & 0xF) continue;
                uint64_t vt = *(const uint64_t*)(b + off);
                if (vt < g_imgLo || vt >= g_imgHi) continue;
                uint32_t idx = *(const uint32_t*)(b + off + 0xC);
                if (idx == 0 || idx >= 256) continue;
                uint64_t cls = *(const uint64_t*)(b + off + 0x10);
                if (!isHeap(cls) || (cls & 0xF)) continue;
                auto& v = S[idx];
                if (v.size() < 64) v.push_back(a + off);
            }
        });
        L(@"  heap candidates (idx<256): distinct index = %zu", S.size());
        std::vector<uint8_t> raw(0x28 * 256);
        if (sr(c0, raw.data(), raw.size())) {
            auto E = [&](int k) { return *(uint64_t*)(raw.data() + (size_t)k * 0x28 + 8); };
            auto verify = [&](uint64_t K) {
                int m = 0, seen = 0;
                for (int k = 1; k < 256; k++) {
                    uint64_t e = E(k); if (!e) continue;
                    seen++;
                    uint64_t o = ror64(e, 48) ^ K;
                    bool ok = false;
                    if (isHeap(o) && !(o & 0xF)) {
                        uint8_t h[0x14];
                        if (sr((uintptr_t)o, h, sizeof h)) {
                            uint64_t vt = *(uint64_t*)h;
                            ok = vt >= g_imgLo && vt < g_imgHi && *(uint32_t*)(h + 0xC) == (uint32_t)k;
                        }
                    }
                    if (ok) m++;
                    else if (seen >= 8 && m < 3) return 0;
                }
                return m;
            };
            bool found = false;
            for (int k0 = 1; k0 < 256 && !found && !g_cancel; k0++) {
                uint64_t e = E(k0);
                if (!e || !S.count(k0)) continue;
                for (uintptr_t X : S[k0]) {
                    uint64_t K = ror64(e, 48) ^ X;
                    int m = verify(K);
                    if (m >= 20) {
                        best.stride = 0x28; best.off = 8; best.score = 1000 + m;
                        best.xf.kind = 3; best.xf.n = 48; best.xf.A = 0; best.xf.B = K;
                        L(@"!!! ITEM KEY K=0x%llx matches=%d (obj = ror(e,48)^K)", (unsigned long long)K, m);
                        found = true; break;
                    }
                }
            }
            if (!found) L(@"  stage B (v7): ไม่เจอ K");
        }
    }
    g_itemOK = best.score >= 8;
    if (!g_itemOK) {
        L(@"!! ไม่เจอ layout ของ item (best score=%d) -> จะใช้ fallback สแกน heap หา UObject", best.score);
        best = ItemLayout();
    }
    g_item = best;
    L(@"ใช้ FUObjectItem: stride=0x%llx  Object* ที่ +0x%x  decode=%@  (score=%d)",
      (unsigned long long)g_item.stride, g_item.off, xfName(g_item.xf), g_item.score);
}

typedef std::unordered_map<uintptr_t, int> VoteMap;
static std::vector<std::pair<uintptr_t, int>> topVotes(const VoteMap& m, int minV, size_t maxN) {
    std::vector<std::pair<uintptr_t, int>> v;
    for (auto& kv : m) if (kv.second >= minV) v.push_back(kv);
    std::sort(v.begin(), v.end(), [](const std::pair<uintptr_t, int>& a, const std::pair<uintptr_t, int>& b) { return a.second > b.second; });
    if (v.size() > maxN) v.resize(maxN);
    return v;
}

// fallback: เมื่อไม่รู้คีย์ — หา chunk จริงในหน่วยความจำด้วยการโหวต แล้วเทียบกับค่าที่ถูกเข้ารหัส
static bool recoverChunks(const GUA& g, const std::vector<uintptr_t>& enc,
                          std::vector<uintptr_t>& chunks, uint64_t& stride) {
    const uint64_t cand[2] = {0x18, 0x10};
    for (int si = 0; si < 2 && !g_cancel; si++) {
        uint64_t st = cand[si];
        VoteMap votes[2];
        stageBegin([NSString stringWithFormat:@"สแกนหา chunk (stride 0x%llx)", (unsigned long long)st]);
        walkRW((size_t)st * 4, [&](uintptr_t a, const uint8_t* b, size_t n, size_t lim) {
            for (size_t i = 0; i < lim && i + st * 4 <= n; i += 8) {
                uintptr_t o[4]; bool good = true;
                for (int k = 0; k < 4; k++) {
                    o[k] = *(const uintptr_t*)(b + i + k * st);
                    if (!isHeap(o[k])) { good = false; break; }
                }
                if (!good) continue;
                uint32_t idx[4]; bool d = true;
                for (int k = 0; k < 4; k++) {
                    uint8_t hb[0x14];
                    if (!sr(o[k], hb, sizeof hb)) { d = false; break; }
                    idx[k] = *(uint32_t*)(hb + kOffIndex);
                }
                if (!d || idx[0] >= g.max) continue;
                if (idx[1] != idx[0] + 1 || idx[2] != idx[0] + 2 || idx[3] != idx[0] + 3) continue;
                uint32_t ci = idx[0] >> 16;
                if (ci > 1) continue;
                votes[ci][a + i - (uintptr_t)(idx[0] & 0xFFFF) * st]++;
            }
        });
        auto t0 = topVotes(votes[0], 20, 400), t1 = topVotes(votes[1], 3, 400);
        L(@"  stride 0x%llx: chunk0 cand=%zu chunk1 cand=%zu", (unsigned long long)st, t0.size(), t1.size());
        if (g.numCh >= 2 && enc[0] && enc[1]) {
            for (auto& x : t0) for (auto& y : t1) {
                int mode = 0; uintptr_t K = 0;
                if ((uintptr_t)(y.first - x.first) == (uintptr_t)(enc[1] - enc[0])) { mode = 1; K = enc[0] - x.first; }
                else if ((x.first ^ y.first) == (enc[0] ^ enc[1])) { mode = 2; K = enc[0] ^ x.first; }
                if (!mode) continue;
                L(@"!!! KEY FOUND mode=%s K=0x%llx", mode == 1 ? "ADD(enc=real+K)" : "XOR(enc=real^K)", (unsigned long long)K);
                for (uint32_t c = 0; c < g.numCh; c++) chunks[c] = mode == 1 ? enc[c] - K : (enc[c] ^ K);
                stride = st;
                return true;
            }
        }
        auto top = topVotes(votes[0], 30000, 1);
        if (!top.empty()) {
            L(@"  ใช้ chunk0 ที่โหวตสูง %p (chunk อื่นอาจขาด)", (void*)top[0].first);
            chunks[0] = top[0].first; stride = st;
            return true;
        }
    }
    return false;
}

static bool resolveChunks(const GUA& g, std::vector<uintptr_t>& chunks, uint64_t& stride) {
    stageBegin(@"ถอดรหัส chunk");
    uint32_t n = g.numCh;
    chunks.assign(n, 0);
    std::vector<uintptr_t> enc(n, 0);
    bool plain = true;
    for (uint32_t c = 0; c < n; c++) {
        if (!rd(g.objs + (uintptr_t)c * 8, enc[c])) enc[c] = 0;
        if (!isHeap(enc[c])) plain = false;
    }
    bool ok = false;
    if (plain) { chunks = enc; ok = true; L(@"chunk table: plain pointers"); }
    else {
        L(@"chunk pointer ไม่ปกติ (เข้ารหัส) -> ลองคีย์ XOR ที่รู้");
        uint64_t k1 = 0, k2 = 0;
        bool all = readKeys(k1, k2);
        if (all) {
            L(@"keys: k1=0x%016llx k2=0x%016llx", (unsigned long long)k1, (unsigned long long)k2);
            all = false;
            const int tryModes[2] = {DM_ROR62, DM_XOR2};
            for (int mi = 0; mi < 2 && !all; mi++) {
                bool good = true;
                for (uint32_t c = 0; c < n; c++) {
                    chunks[c] = (uintptr_t)decodeWith(tryModes[mi], enc[c], k1, k2);
                    if (!isHeap(chunks[c])) { good = false; break; }
                }
                if (good) { all = true; g_chunkMode = tryModes[mi]; L(@"chunk decode = %s", modeName(g_chunkMode)); }
            }
        }
        if (all) { ok = true; L(@"ถอดรหัสด้วยคีย์ที่รู้สำเร็จ (%u chunks)", n); }
        else {
            chunks.assign(n, 0);
            L(@"คีย์ที่รู้ใช้ไม่ได้ -> auto-recover");
            if (g.max) {
                uint64_t s2 = 0x18;
                ok = recoverChunks(g, enc, chunks, s2);
                if (ok) { stride = s2; L(@"chunk0 = %p", (void*)chunks[0]); detectItemLayout(chunks[0], g.num); stride = g_item.stride; return true; }
            }
        }
    }
    if (!ok || !chunks[0]) return false;
    L(@"chunk0 = %p", (void*)chunks[0]);
    detectItemLayout(chunks[0], g.num);
    stride = g_item.stride;
    return true;
}

struct Obj { uint32_t idx; uintptr_t addr, cls, outer; uint32_t nameIdx, nameNum; };

static void enumerateObjects(const GUA& g, const std::vector<uintptr_t>& chunks, uint64_t stride, std::vector<Obj>& objs) {
    stageBegin(@"ดึง objects");
    objs.reserve(g.num);
    std::vector<uint8_t> cbuf;
    uint64_t k1 = 0, k2 = 0; readKeys(k1, k2);
    for (uint32_t ci = 0; ci < g.numCh && ci < chunks.size() && !g_cancel; ci++) {
        stageProg((double)ci / g.numCh);
        if (!chunks[ci]) continue;
        uint32_t first = ci << 16;
        if (g.num <= first) break;
        uint32_t cnt = std::min<uint32_t>(0x10000, g.num - first);
        cbuf.assign((size_t)cnt * stride, 0);
        if (!sr(chunks[ci], cbuf.data(), cbuf.size())) { L(@"  chunk %u อ่านไม่ได้ @%p", ci, (void*)chunks[ci]); continue; }
        for (uint32_t k = 0; k < cnt; k++) {
            uint64_t oe = *(uint64_t*)(cbuf.data() + (size_t)k * stride + g_item.off);
            if (!oe) continue;
            uint64_t o = xfApply(g_item.xf, oe);
            if (!isHeap(o)) continue;
            uint8_t b[0x28];
            if (!sr((uintptr_t)o, b, sizeof b)) continue;
            Obj ob;
            ob.idx = first + k; ob.addr = (uintptr_t)o;
            ob.cls = *(uintptr_t*)(b + kOffClass);
            ob.nameIdx = *(uint32_t*)(b + kOffName);
            ob.nameNum = *(uint32_t*)(b + kOffName + 4);
            ob.outer = *(uintptr_t*)(b + kOffOuter);
            objs.push_back(ob);
        }
    }
    L(@"objects = %zu", objs.size());
}

// fallback: ถ้าถอดรหัส FUObjectItem ไม่ได้ -> สแกน heap หา UObject ตรง ๆ
// เงื่อนไข: vtable อยู่ใน image, Index(+0xC) < Num, Class(+0x10) เป็น pointer ที่ชี้ไปยัง UObject อีกตัวที่เจอด้วย
static void heapScanObjects(const GUA& g, std::vector<Obj>& objs) {
    stageBegin(@"สแกน heap หา UObject (fallback)");
    std::vector<Obj> cs; cs.reserve(1 << 20);
    walkRW(0x40, [&](uintptr_t a, const uint8_t* b, size_t n, size_t lim) {
        for (size_t off = 0; off < lim && off + 0x28 <= n; off += 8) {
            if ((a + off) & 0xF) continue;
            uint64_t vt = *(const uint64_t*)(b + off);
            if (vt < g_imgLo || vt >= g_imgHi || (vt & 7)) continue;
            uint32_t idx = *(const uint32_t*)(b + off + kOffIndex);
            if (idx >= g.num) continue;
            uint64_t cls = *(const uint64_t*)(b + off + kOffClass);
            if (!isHeap(cls) || (cls & 0xF)) continue;
            uint64_t outer = *(const uint64_t*)(b + off + kOffOuter);
            if (outer && (!isHeap(outer) || (outer & 0xF))) continue;
            if (cs.size() >= 2500000) return;
            Obj o; o.idx = idx; o.addr = a + off; o.cls = (uintptr_t)cls; o.outer = (uintptr_t)outer;
            o.nameIdx = *(const uint32_t*)(b + off + kOffName); o.nameNum = *(const uint32_t*)(b + off + kOffName + 4);
            cs.push_back(o);
        }
    });
    L(@"  heap candidates = %zu", cs.size());
    std::unordered_map<uintptr_t, char> addrs; addrs.reserve(cs.size() * 2);
    for (auto& o : cs) addrs[o.addr] = 1;
    std::vector<char> seen(g.num, 0);
    for (auto& o : cs) {
        if (!addrs.count(o.cls)) continue;      // class ต้องเป็น UObject ที่เจอด้วย
        if (seen[o.idx]) continue;
        seen[o.idx] = 1;
        objs.push_back(o);
    }
    std::sort(objs.begin(), objs.end(), [](const Obj& x, const Obj& y) { return x.idx < y.idx; });
    L(@"objects (heap fallback) = %zu", objs.size());
}

// =====================================================================
//  2) FNamePool (GNames)
// =====================================================================
struct NamePool { std::vector<uintptr_t> blocks; int shift = 6; uintptr_t arrayAddr = 0; bool ok = false; uint8_t xk = 0; };
static NamePool g_np;

// block0 ขึ้นต้นด้วย entry "None" ตามด้วย "ByteProperty" เสมอ
static bool sigAt(uintptr_t blk, int& shift) {
    uint8_t t[20];
    if (!sr(blk, t, sizeof t)) return false;
    if (memcmp(t + 2, "None", 4) != 0 || memcmp(t + 8, "ByteProperty", 12) != 0) return false;
    uint16_t h0 = *(uint16_t*)t, h1 = *(uint16_t*)(t + 6);
    if ((h0 >> 6) == 4 && (h1 >> 6) == 12) { shift = 6; return true; }   // UE5 / 4.25+
    if ((h0 >> 1) == 4 && (h1 >> 1) == 12) { shift = 1; return true; }   // UE4 เก่า
    return false;
}

// ให้คะแนน (%) ว่า 24 entry แรกของ block หน้าตาเป็นชื่อปกติไหม (header len + ASCII) — xk = คีย์ XOR ต่อไบต์ (0 = ไม่เข้ารหัส)
static int nameScoreBuf(const uint8_t* buf, size_t n, int shift, uint8_t xk) {
    size_t off = 0; int good = 0, tot = 0;
    while (off + 2 <= n && tot < 24) {
        uint16_t h = (uint16_t)((buf[off] ^ xk) | ((buf[off + 1] ^ xk) << 8));
        uint32_t len = h >> shift; bool wide = h & 1;
        if (!len || len > 200) break;
        size_t bytes = (size_t)len * (wide ? 2 : 1);
        if (off + 2 + bytes > n) break;
        bool ok = true;
        if (!wide) for (uint32_t j = 0; j < len; j++) { uint8_t c = buf[off + 2 + j] ^ xk; if (c < 0x20 || c > 0x7e) { ok = false; break; } }
        tot++; if (ok) good++;
        off += (2 + bytes + 1) & ~(size_t)1;
    }
    return tot >= 8 ? good * 100 / tot : -1;
}

struct BHit { uintptr_t at; int k; bool exact; };

// หา FNameEntryAllocator::Blocks[8192] จาก "โครงสร้าง" — ไม่ต้องรู้เนื้อชื่อ:
//   [u32 CurrentBlock][u32 CurrentByteCursor][ptr Blocks[0..k-1]][0 0 0 ...]   (k = CurrentBlock+1)
static void scanBlocksArray(uintptr_t a, const uint8_t* b, size_t n, size_t lim, std::vector<BHit>& hits) {
    for (size_t off = 8; off < lim && off + 16 <= n; off += 8) {
        uint64_t q0 = *(const uint64_t*)(b + off), q1 = *(const uint64_t*)(b + off + 8);
        if (!isHeap(q0) || !isHeap(q1) || (q0 & 0xF) || (q1 & 0xF)) continue;
        size_t k = 0;
        while (k < 8192 && off + (k + 1) * 8 <= n && isHeap(*(const uint64_t*)(b + off + k * 8)) && !((*(const uint64_t*)(b + off + k * 8)) & 0xF)) k++;
        if (k < 2 || k >= 8192) continue;
        if (off + (k + 16) * 8 > n) continue;
        bool zeros = true;
        for (size_t z = 0; z < 16; z++) if (*(const uint64_t*)(b + off + (k + z) * 8)) { zeros = false; break; }
        if (!zeros) continue;
        uint32_t cur = *(const uint32_t*)(b + off - 8), cursor = *(const uint32_t*)(b + off - 4);
        if (cursor > 0x20000 || (cur != k - 1 && cur != k)) continue;     // ตัด sub-run / ข้อมูลมั่ว
        if (hits.size() < 64) { BHit h = {a + off, (int)k, cur == k - 1}; hits.push_back(h); }
        off += (k - 1) * 8;
    }
}

static bool tryAdoptBlocks(const BHit& h) {
    std::vector<uintptr_t> blocks;
    for (int k = 0; k < h.k; k++) { uintptr_t v = 0; if (!rd(h.at + (uintptr_t)k * 8, v) || !isHeap(v)) break; blocks.push_back(v); }
    if (blocks.size() < 2) return false;
    uint8_t buf[0x600];
    if (!sr(blocks[0], buf, sizeof buf)) { L(@"  block0 %p อ่านไม่ได้", (void*)blocks[0]); return false; }
    {   // log ดิบ ไว้ตรวจ
        NSMutableString* hx = [NSMutableString string];
        for (int j = 0; j < 0x60; j++) [hx appendFormat:@"%02x%@", buf[j], (j % 16 == 15) ? @"\n      " : @" "];
        L(@"  block0 @%p raw:\n      %@", (void*)blocks[0], hx);
    }
    {   // v9 diag: แสดง printable run ใน block0 พร้อม offset + byte ก่อนหน้า 17 ไบต์ เพื่อดู stride/header จริง
        int shown = 0; size_t i = 0;
        while (i < sizeof buf && shown < 24) {
            size_t j = i;
            while (j < sizeof buf && buf[j] >= 0x20 && buf[j] <= 0x7e) j++;
            if (j - i >= 4 && i >= 1) {
                NSMutableString* hd = [NSMutableString string];
                for (size_t q = (i >= 17 ? i - 17 : 0); q < i; q++) [hd appendFormat:@"%02x ", buf[q]];
                L(@"  v9 str@+0x%zx len=%zu lenbyte=0x%02x hdr=[%@] '%.*s'", i, j - i, buf[i - 1], hd, (int)MIN((size_t)40, j - i), (const char*)(buf + i));
                shown++;
            }
            i = j + 1;
        }
        bool hasNone = memmem(buf, sizeof buf, "None", 4) != nullptr;
        bool hasBP = memmem(buf, sizeof buf, "ByteProperty", 12) != nullptr;
        L(@"  v9 block0 มี None=%d ByteProperty=%d", hasNone, hasBP);
    }
    int bestSc = -1, bestSh = 6, bestK = 0;
    const int shifts[2] = {6, 1};
    for (int si = 0; si < 2; si++) {
        int sc = nameScoreBuf(buf, sizeof buf, shifts[si], 0);
        if (sc > bestSc) { bestSc = sc; bestSh = shifts[si]; bestK = 0; }
    }
    if (bestSc < 75) {   // ลองคีย์ XOR ต่อไบต์ (เกมที่เข้ารหัสชื่อแบบง่าย ๆ)
        for (int xk = 1; xk < 256; xk++) for (int si = 0; si < 2; si++) {
            int sc = nameScoreBuf(buf, sizeof buf, shifts[si], (uint8_t)xk);
            if (sc > bestSc) { bestSc = sc; bestSh = shifts[si]; bestK = xk; }
        }
    }
    L(@"  Blocks[] @%p (image+0x%lx) k=%d  name-score=%d%% shift=%d xor=0x%02x", (void*)h.at, (unsigned long)(h.at - g_base), h.k, bestSc, bestSh, bestK);
    if (bestSc < 75) return false;
    {   // v7: กัน false positive — block0 ที่ถอดแล้วต้องมี "None" หรือ "ByteProperty"
        std::vector<uint8_t> d(buf, buf + sizeof buf);
        if (bestK) for (auto& c : d) c ^= (uint8_t)bestK;
        bool hasName = memmem(d.data(), d.size(), "None", 4) || memmem(d.data(), d.size(), "ByteProperty", 12);
        if (!hasName) { L(@"  ข้าม: block0 ไม่มี None/ByteProperty"); return false; }
    }
    g_np.blocks = blocks; g_np.shift = bestSh; g_np.xk = (uint8_t)bestK; g_np.arrayAddr = h.at; g_np.ok = true;
    return true;
}

static bool findPoolByNone(void);
static bool findNamePool(void) {
    g_np = NamePool();
    // ---- 1) โครงสร้าง Blocks[] ใน __DATA ----
    stageBegin(@"หา GNames (โครงสร้าง Blocks[] ใน __DATA)");
    std::vector<BHit> hits;
    {
        std::vector<Range> segs; dataSegments(segs);
        g_wDone = 0; g_wTotal = 0;
        for (auto& s : segs) g_wTotal += (double)(s.second - s.first);
        for (auto& s : segs)
            walkRange(s.first, s.second, 0x11000, [&](uintptr_t a, const uint8_t* b, size_t n, size_t lim) { scanBlocksArray(a, b, n, lim, hits); });
    }
    L(@"GNames: Blocks[] candidates ใน __DATA = %zu", hits.size());
    std::sort(hits.begin(), hits.end(), [](const BHit& x, const BHit& y) { return x.exact != y.exact ? x.exact : x.k > y.k; });
    for (auto& h : hits) if (tryAdoptBlocks(h)) { L(@"GNames OK (__DATA): %zu blocks", g_np.blocks.size()); return true; }

    // ---- 2) โครงสร้างเดียวกันใน heap (กรณี FNamePool ถูก new บน heap) ----
    L(@"GNames: ลองสแกน heap หา Blocks[]");
    stageBegin(@"สแกน heap หา Blocks[] ของ FNamePool");
    hits.clear();
    walkRW(0x11000, [&](uintptr_t a, const uint8_t* b, size_t n, size_t lim) { scanBlocksArray(a, b, n, lim, hits); });
    L(@"GNames: Blocks[] candidates ใน heap = %zu", hits.size());
    std::sort(hits.begin(), hits.end(), [](const BHit& x, const BHit& y) { return x.exact != y.exact ? x.exact : x.k > y.k; });
    for (size_t i = 0; i < hits.size() && i < 16; i++) if (tryAdoptBlocks(hits[i])) { L(@"GNames OK (heap): %zu blocks", g_np.blocks.size()); return true; }

    // ---- 3) วิธีเดิม: หา block0 จาก "None"+"ByteProperty" (ได้เฉพาะ block 0) ----
    L(@"GNames: ไม่เจอโครงสร้าง -> สแกน heap หา block0 จาก string");
    stageBegin(@"สแกน heap หา FNamePool block0");
    std::vector<uintptr_t> cands;
    walkRW(0x20, [&](uintptr_t a, const uint8_t* b, size_t n, size_t lim) {
        for (size_t off = 0; off + 20 <= n && off < lim; off += 8) {
            if (b[off + 2] != 'N' || b[off + 3] != 'o' || b[off + 4] != 'n' || b[off + 5] != 'e') continue;
            if (memcmp(b + off + 8, "ByteProperty", 12) != 0) continue;
            if (cands.size() < 16) cands.push_back(a + off);
        }
    });
    for (uintptr_t c : cands) {
        int sh = 0;
        if (sigAt(c, sh)) {
            g_np.blocks.assign(1, c); g_np.shift = sh; g_np.ok = true;
            L(@"GNames block0 = %p (เฉพาะ block 0, ชื่อ index >= 0x10000 จะไม่ถูกแปลง)", (void*)c);
            return true;
        }
    }
    if (findPoolByNone()) return true;
    L(@"!! ไม่เจอ GNames — จะออกเป็น N<index> แทนชื่อ (ส่ง log 'block0 raw' ด้านบนมาให้ดู)");
    return false;
}

static bool readName(uint32_t idx, std::string& out) {
    if (!g_np.ok) return false;
    uint32_t b = idx >> 16, o = idx & 0xFFFF;
    if (b >= g_np.blocks.size() || !g_np.blocks[b]) return false;
    uintptr_t a = g_np.blocks[b] + (uintptr_t)o * 2;
    uint16_t h = 0;
    if (!rd(a, h)) return false;
    if (g_np.xk) h ^= (uint16_t)(g_np.xk | (g_np.xk << 8));
    bool wide = h & 1;
    uint32_t len = h >> g_np.shift;
    if (len == 0 || len > 1024) return false;
    if (wide) {
        std::vector<uint16_t> w(len);
        if (!sr(a + 2, w.data(), (size_t)len * 2)) return false;
        if (g_np.xk) for (auto& x : w) x ^= (uint16_t)(g_np.xk | (g_np.xk << 8));
        NSString* ns = [[NSString alloc] initWithCharacters:(const unichar*)w.data() length:len];
        const char* u = ns.UTF8String;
        out = u ? u : "";
    } else {
        out.assign(len, 0);
        if (!sr(a + 2, &out[0], len)) return false;
        if (g_np.xk) for (auto& c : out) c ^= (char)g_np.xk;
    }
    return true;
}

static size_t dumpAllNames(NSString* path) {
    FILE* f = fopen(path.UTF8String, "w");
    if (!f) return 0;
    size_t total = 0;
    const size_t BS = 0x20000;
    std::vector<uint8_t> buf(BS);
    for (size_t b = 0; b < g_np.blocks.size() && !g_cancel; b++) {
        stageProg((double)b / g_np.blocks.size());
        if (!g_np.blocks[b] || !sr(g_np.blocks[b], buf.data(), BS)) continue;
        if (g_np.xk) for (auto& c : buf) c ^= g_np.xk;
        size_t off = 0;
        while (off + 2 <= BS) {
            uint16_t h = *(uint16_t*)(buf.data() + off);
            uint32_t len = h >> g_np.shift; bool wide = h & 1;
            if (!len) break;
            size_t bytes = (size_t)len * (wide ? 2 : 1);
            if (off + 2 + bytes > BS) break;
            uint32_t idx = (uint32_t)((b << 16) | (off / 2));
            if (wide) {
                NSString* ns = [[NSString alloc] initWithCharacters:(const unichar*)(buf.data() + off + 2) length:len];
                fprintf(f, "%u\t%s\n", idx, ns.UTF8String ? ns.UTF8String : "");
            } else {
                fprintf(f, "%u\t%.*s\n", idx, (int)len, (const char*)(buf.data() + off + 2));
            }
            off += (2 + bytes + 1) & ~(size_t)1;
            total++;
        }
    }
    fclose(f);
    return total;
}

// =====================================================================
//  3) เขียนไฟล์ผลลัพธ์
// =====================================================================
static NSString* docPath(NSString* n) { return [g_docs stringByAppendingPathComponent:n]; }

// =====================================================================
//  v8) known-plaintext: จับคู่ UObject จริง (จาก heap) กับ FUObjectItem ที่ index เดียวกัน
//      -> หา stride / คอลัมน์ / สูตรถอดรหัส Object* อัตโนมัติ + ส่งออก ue_pairs.txt ให้วิเคราะห์ต่อ
// =====================================================================
static inline uint64_t bswap64v(uint64_t x) { return __builtin_bswap64(x); }

static bool diagItemPairs(const GUA& g, const std::vector<uintptr_t>& chunks, const std::vector<Obj>& objs) {
    stageBegin(@"วิเคราะห์ FUObjectItem (known-plaintext)");
    NSMutableString* out = [NSMutableString string];
    std::vector<const Obj*> good;
    for (auto& o : objs)
        if (o.idx < g.num && (o.idx >> 16) < chunks.size() && chunks[o.idx >> 16]) good.push_back(&o);
    [out appendFormat:@"known UObject pairs = %zu (num=%u)\n", good.size(), g.num];
    L(@"known-plaintext pairs = %zu", good.size());
    const uint32_t strides[] = {0x18, 0x28, 0x20, 0x10, 0x30};
    bool solved = false;
    for (uint32_t st : strides) {
        struct P { uint32_t idx; uintptr_t addr; uint64_t w[6]; };
        std::vector<P> ps;
        for (auto* o : good) {
            P p; p.idx = o->idx; p.addr = o->addr; memset(p.w, 0, sizeof p.w);
            uintptr_t at = chunks[o->idx >> 16] + (uintptr_t)(o->idx & 0xFFFF) * st;
            uint8_t b[0x30]; memset(b, 0, sizeof b);
            if (!sr(at, b, st)) continue;
            memcpy(p.w, b, st);
            ps.push_back(p);
        }
        [out appendFormat:@"\n=== stride 0x%x  (%zu pairs) ===\n", st, ps.size()];
        for (size_t i = 0; i < ps.size() && i < 60; i++) {
            [out appendFormat:@"idx=%u obj=0x%lx |", ps[i].idx, (unsigned long)ps[i].addr];
            for (uint32_t c = 0; c < st / 8; c++) [out appendFormat:@" %016llx", (unsigned long long)ps[i].w[c]];
            [out appendString:@"\n"];
        }
        if (ps.size() < 6) continue;
        size_t need = std::max<size_t>(5, ps.size() * 6 / 10);
        // op: 0 xor  1 add(K=T(e)-p)  2 xor idx  3 xor idx*8  4 xor idx*stride
        for (uint32_t col = 0; col < st / 8 && !solved; col++)
        for (int bs = 0; bs < 2 && !solved; bs++)
        for (int rot = 0; rot < 64 && !solved; rot++)
        for (int op = 0; op < 5 && !solved; op++) {
            std::unordered_map<uint64_t, int> votes;
            uint64_t bestK = 0; int bestN = 0;
            for (auto& p : ps) {
                uint64_t t = p.w[col]; if (bs) t = bswap64v(t); t = ror64(t, rot);
                uint64_t K;
                switch (op) {
                    case 1: K = t - (uint64_t)p.addr; break;
                    case 2: K = t ^ (uint64_t)p.addr ^ (uint64_t)p.idx; break;
                    case 3: K = t ^ (uint64_t)p.addr ^ ((uint64_t)p.idx * 8); break;
                    case 4: K = t ^ (uint64_t)p.addr ^ ((uint64_t)p.idx * st); break;
                    default: K = t ^ (uint64_t)p.addr; break;
                }
                int c = ++votes[K];
                if (c > bestN) { bestN = c; bestK = K; }
            }
            if ((size_t)bestN >= need) {
                L(@"*** SOLVED item: stride=0x%x col=%u bswap=%d ror=%d op=%d K=0x%llx votes=%d/%zu",
                  st, col, bs, rot, op, (unsigned long long)bestK, bestN, ps.size());
                [out appendFormat:@"\n*** SOLVED stride=0x%x col=%u bswap=%d ror=%d op=%d K=0x%llx votes=%d/%zu\n",
                    st, col, bs, rot, op, (unsigned long long)bestK, bestN, ps.size()];
                if (!bs && (op == 0 || op == 1)) {
                    g_item.stride = st; g_item.off = col * 8; g_item.xf = Xf();
                    if (op == 0) { g_item.xf.kind = 3; g_item.xf.A = 0; g_item.xf.n = rot; g_item.xf.B = bestK; }
                    else if (rot == 0) { g_item.xf.kind = 1; g_item.xf.A = bestK; }
                    else continue;
                    g_item.score = bestN; g_itemOK = true; solved = true;
                }
            }
        }
        if (solved) break;
    }
    if (!solved) { L(@"item: ยังหาสูตรถอดรหัสไม่ได้ (ดู ue_pairs.txt)"); [out appendString:@"\nnot solved\n"]; }
    [out writeToFile:docPath(@"ue_pairs.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
    return solved;
}

// หา FNamePool จาก entry "None" (header+string) โดยไม่ต้องมี "ByteProperty" แล้วหา Blocks[] ที่ชี้มาที่ block0
static bool findPoolByNone(void) {
    stageBegin(@"สแกน entry 'None' (v8)");
    std::vector<uintptr_t> cands;
    walkRW(0x20, [&](uintptr_t a, const uint8_t* b, size_t n, size_t lim) {
        for (size_t off = 0; off + 8 <= n && off < lim; off += 8) {
            if (b[off + 2] != 'N' || b[off + 3] != 'o' || b[off + 4] != 'n' || b[off + 5] != 'e') continue;
            uint16_t h = *(const uint16_t*)(b + off);
            if (h != (4 << 6) && h != (4 << 1)) continue;
            if (cands.size() < 64) cands.push_back(a + off);
        }
    });
    L(@"None-candidates = %zu", cands.size());
    uintptr_t best = 0; int bestSc = -1, bestSh = 6;
    for (size_t i = 0; i < cands.size(); i++) {
        uint8_t buf[0x600];
        if (!sr(cands[i], buf, sizeof buf)) continue;
        uint16_t h = *(uint16_t*)buf; int sh = (h == (4 << 6)) ? 6 : 1;
        int sc = nameScoreBuf(buf, sizeof buf, sh, 0);
        if (i < 8) {
            NSMutableString* hx = [NSMutableString string];
            for (int j = 0; j < 0x30; j++) [hx appendFormat:@"%02x%@", buf[j], (j % 16 == 15) ? @"\n      " : @" "];
            L(@"  None@%p score=%d%%\n      %@", (void*)cands[i], sc, hx);
        }
        if (sc > bestSc) { bestSc = sc; best = cands[i]; bestSh = sh; }
    }
    if (!best || bestSc < 60) { L(@"None: ไม่มี candidate ที่คะแนนพอ (best=%d%%)", bestSc); return false; }
    L(@"None: ใช้ block0 = %p (score %d%%) -> หา Blocks[] ที่ชี้มา", (void*)best, bestSc);
    std::vector<uintptr_t> refs;
    walkRW(0x10, [&](uintptr_t a, const uint8_t* b, size_t n, size_t lim) {
        for (size_t off = 0; off + 8 <= n && off < lim; off += 8)
            if (*(const uint64_t*)(b + off) == (uint64_t)best && refs.size() < 16) refs.push_back(a + off);
    });
    L(@"  referrers = %zu", refs.size());
    std::vector<uintptr_t> bestBlocks; uintptr_t bestAt = 0;
    for (uintptr_t r : refs) {
        std::vector<uintptr_t> bl;
        for (int k = 0; k < 8192; k++) { uintptr_t v = 0; if (!rd(r + (uintptr_t)k * 8, v) || !isHeap(v)) break; bl.push_back(v); }
        L(@"  ref @%p (image+0x%lx) consecutive ptrs=%zu", (void*)r, (unsigned long)(r - g_base), bl.size());
        if (bl.size() > bestBlocks.size()) { bestBlocks = bl; bestAt = r; }
    }
    g_np.blocks = bestBlocks.empty() ? std::vector<uintptr_t>(1, best) : bestBlocks;
    g_np.shift = bestSh; g_np.xk = 0; g_np.arrayAddr = bestAt; g_np.ok = true;
    L(@"GNames OK (None-scan): %zu blocks", g_np.blocks.size());
    return true;
}

static void writeOutputs(const GUA& g, uint64_t stride, const std::vector<Obj>& objs) {
    std::unordered_map<uintptr_t, uint32_t> pos; pos.reserve(objs.size() * 2);
    for (size_t i = 0; i < objs.size(); i++) pos[objs[i].addr] = (uint32_t)i;

    std::unordered_map<uint32_t, std::string> cache; cache.reserve(1 << 16);
    auto baseName = [&](uint32_t idx) -> const std::string& {
        auto it = cache.find(idx);
        if (it != cache.end()) return it->second;
        std::string s;
        if (!readName(idx, s)) { char t[24]; snprintf(t, sizeof t, "N%08x", idx); s = t; }
        return cache.emplace(idx, std::move(s)).first->second;
    };
    auto nm = [&](uint32_t idx, uint32_t num) -> std::string {
        std::string s = baseName(idx);
        if (num) s += "_" + std::to_string(num - 1);
        return s;
    };
    auto fullPath = [&](const Obj& o) -> std::string {
        std::string s = nm(o.nameIdx, o.nameNum);
        uintptr_t cur = o.outer; int depth = 0;
        while (cur && depth++ < 24) {
            auto it = pos.find(cur);
            if (it == pos.end()) { s = "?." + s; break; }
            const Obj& p = objs[it->second];
            s = nm(p.nameIdx, p.nameNum) + "." + s;
            cur = p.outer;
        }
        return s;
    };
    auto clsName = [&](uintptr_t c) -> std::string {
        auto it = pos.find(c);
        if (it == pos.end()) return "?";
        return nm(objs[it->second].nameIdx, objs[it->second].nameNum);
    };

    // ---- ue_objects.txt ----
    stageBegin(@"เขียน ue_objects.txt");
    std::unordered_map<uintptr_t, int> hist;
    {
        FILE* f = fopen(docPath(@"ue_objects.txt").UTF8String, "w");
        if (f) {
            for (size_t i = 0; i < objs.size() && !g_cancel; i++) {
                const Obj& o = objs[i];
                if ((i & 0x3FFF) == 0) stageProg((double)i / objs.size());
                hist[o.cls]++;
                fprintf(f, "[%06u] 0x%lx  %s  %s\n", o.idx, (unsigned long)o.addr, clsName(o.cls).c_str(), fullPath(o).c_str());
            }
            fclose(f);
        }
    }
    // ---- ue_classes.txt ----
    {
        std::vector<std::pair<uintptr_t, int>> v(hist.begin(), hist.end());
        std::sort(v.begin(), v.end(), [](const std::pair<uintptr_t, int>& a, const std::pair<uintptr_t, int>& b) { return a.second > b.second; });
        FILE* f = fopen(docPath(@"ue_classes.txt").UTF8String, "w");
        if (f) {
            for (auto& kv : v) fprintf(f, "%d\t%s\t0x%lx\n", kv.second, clsName(kv.first).c_str(), (unsigned long)kv.first);
            fclose(f);
        }
        L(@"classes = %zu  (ดู ue_classes.txt)", v.size());
        for (size_t i = 0; i < v.size() && i < 15; i++)
            L(@"  %6d  %s", v[i].second, clsName(v[i].first).c_str());
    }
    // ---- ue_names.txt ----
    if (g_np.ok && !g_cancel) {
        stageBegin(@"เขียน ue_names.txt");
        size_t n = dumpAllNames(docPath(@"ue_names.txt"));
        L(@"names = %zu", n);
    }
    // ---- ue_offsets.txt ----
    {
        NSMutableString* s = [NSMutableString string];
        [s appendFormat:@"image base (runtime) = 0x%lx\nASLR slide = 0x%lx\n", (unsigned long)g_base, (unsigned long)g_slide];
        [s appendFormat:@"\n[GUObjectArray]\n  runtime = 0x%lx\n  RVA     = 0x%lx   (IDA/Ghidra = 0x%lx)\n",
         (unsigned long)g.addr, (unsigned long)(g.addr - g_base), (unsigned long)(g.addr - g_slide)];
        [s appendFormat:@"  Objects(+0x10) = 0x%lx  Max=%u Num=%u NumChunks=%u\n  FUObjectItem stride = 0x%llx\n",
         (unsigned long)g.objs, g.max, g.num, g.numCh, (unsigned long long)stride];
        [s appendFormat:@"  chunk decode = %s ; item Object* at +0x%x decode = %s\n  chunk = k2 ^ ror64(enc ^ k1, 62), k1@0x%lx k2@0x%lx (static)\n",
         modeName(g_chunkMode), g_item.off, xfName(g_item.xf).UTF8String, (unsigned long)kKey1Static, (unsigned long)kKey2Static];
        [s appendFormat:@"  chunk key1 = 0x%lx  key2 = 0x%lx (static)\n", (unsigned long)kKey1Static, (unsigned long)kKey2Static];
        if (g_np.ok) {
            [s appendFormat:@"\n[GNames / FNamePool]\n  Blocks[] runtime = 0x%lx\n", (unsigned long)g_np.arrayAddr];
            if (g_np.arrayAddr >= g_imgLo && g_np.arrayAddr < g_imgHi)
                [s appendFormat:@"  RVA = 0x%lx   (IDA/Ghidra = 0x%lx)\n", (unsigned long)(g_np.arrayAddr - g_base), (unsigned long)(g_np.arrayAddr - g_slide)];
            [s appendFormat:@"  blocks = %zu   entry header len shift = %d\n  stride = 2, BlockOffsetBits = 16\n", g_np.blocks.size(), g_np.shift];
        } else [s appendString:@"\n[GNames] not found\n"];
        if (g_np.ok && g_np.xk) [s appendFormat:@"  name bytes XOR key = 0x%02x\n", g_np.xk];
        [s appendFormat:@"\n[UObject offsets]\n  Index=0x%x Class=0x%x Name=0x%x Outer=0x%x\n", kOffIndex, kOffClass, kOffName, kOffOuter];
        [s writeToFile:docPath(@"ue_offsets.txt") atomically:YES encoding:NSUTF8StringEncoding error:nil];
        L(@"%@", s);
    }
}

static void runDump(void) {
    @autoreleasepool {
        g_cancel = false;
        @synchronized(g_lock) { [g_log setString:@""]; }
        if (g_logfp) fclose(g_logfp);
        g_logfp = fopen(docPath(@"ue_dump.txt").UTF8String, "w");
        g_base = (uintptr_t)_dyld_get_image_header(0);
        g_slide = _dyld_get_image_vmaddr_slide(0);
        imageRange();
        g_np = NamePool(); g_itemOK = false;
        L(@"=== UE DUMP v8  base=%p slide=0x%lx ===", (void*)g_base, (unsigned long)g_slide);

        GUA g;
        if (!findGUObjectArray(g) || g_cancel) goto finish;
        {
            std::vector<uintptr_t> chunks; uint64_t stride = 0x18;
            if (!resolveChunks(g, chunks, stride)) { L(@"!! ถอดรหัส chunk ไม่สำเร็จ"); goto finish; }
            if (g_cancel) goto finish;
            findNamePool();
            if (g_cancel) goto finish;
            std::vector<Obj> objs;
            if (g_itemOK) enumerateObjects(g, chunks, stride, objs);
            if (!g_itemOK || objs.size() < 100) {
                if (g_itemOK) L(@"enumerate ได้น้อยผิดปกติ (%zu) -> ใช้ fallback", objs.size());
                objs.clear();
                heapScanObjects(g, objs);
                if (!g_itemOK && !objs.empty() && diagItemPairs(g, chunks, objs)) {   // v8: ได้สูตรจาก known-plaintext
                    std::vector<Obj> o2; stride = g_item.stride;
                    enumerateObjects(g, chunks, stride, o2);
                    if (o2.size() > objs.size()) objs.swap(o2);
                }
            }
            if (g_cancel || objs.empty()) goto finish;
            for (size_t i = 0; i < objs.size() && i < 6; i++) {   // log ดิบของ object แรก ๆ ไว้ตรวจ offset Name/Class
                uint8_t hb[0x28];
                if (!sr(objs[i].addr, hb, sizeof hb)) continue;
                NSMutableString* hx = [NSMutableString string];
                for (int j = 0; j < 0x28; j++) [hx appendFormat:@"%02x%s", hb[j], (j % 8 == 7) ? " " : ""];
                L(@"obj[%u] @%p: %@", objs[i].idx, (void*)objs[i].addr, hx);
            }
            writeOutputs(g, stride, objs);
        }
    finish:
        stageProg(1);
        L(g_cancel ? @"=== CANCELLED ===" : @"=== DONE ===");
        if (g_logfp) { fclose(g_logfp); g_logfp = NULL; }
    }
}

// =====================================================================
//  UI — เมนูลอย
// =====================================================================
static NSString* fmtT(double s) {
    if (!isfinite(s) || s < 0) return @"--";
    int t = (int)(s + 0.5);
    return t >= 60 ? [NSString stringWithFormat:@"%d นาที %02d วิ", t / 60, t % 60]
                   : [NSString stringWithFormat:@"%d วิ", t];
}

static NSArray<NSURL*>* outputFiles(void) {
    NSMutableArray<NSURL*>* a = [NSMutableArray array];
    NSArray* names = @[@"ue_offsets.txt", @"ue_classes.txt", @"ue_objects.txt", @"ue_names.txt", @"ue_pairs.txt", @"ue_dump.txt"];
    for (NSString* n in names) {
        NSString* p = docPath(n);
        if ([[NSFileManager defaultManager] fileExistsAtPath:p]) [a addObject:[NSURL fileURLWithPath:p]];
    }
    return a;
}

static UIButton* mkBtn(NSString* title, UIColor* bg, void (^act)(void)) {
    UIButton* b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:13 weight:UIFontWeightSemibold];
    b.backgroundColor = bg;
    b.layer.cornerRadius = 10;
    [b addAction:[UIAction actionWithHandler:^(UIAction* a) { act(); }] forControlEvents:UIControlEventTouchUpInside];
    [b.heightAnchor constraintEqualToConstant:38].active = YES;
    return b;
}

// window ที่ปล่อยทัชทะลุไปที่เกมเมื่อไม่ได้แตะ UI ของเรา
@interface UEPassWindow : UIWindow @end
@implementation UEPassWindow
- (UIView*)hitTest:(CGPoint)p withEvent:(UIEvent*)e {
    UIView* v = [super hitTest:p withEvent:e];
    if (v == self || v == self.rootViewController.view) return nil;
    return v;
}
@end

@interface UEMenu : NSObject
+ (instancetype)shared;
- (void)installWhenReady;
@end

@implementation UEMenu {
    UEPassWindow* _win;
    UIButton* _fab;
    UIView* _panel;
    UILabel* _stageLbl; UILabel* _infoLbl;
    UIProgressView* _bar;
    UITextView* _tv;
    UIButton* _runBtn;
    NSTimer* _timer;
    BOOL _open;
    NSUInteger _lastLen;
    NSString* _toast; CFAbsoluteTime _toastUntil;
    int _tries;
}

+ (instancetype)shared {
    static UEMenu* m; static dispatch_once_t once;
    dispatch_once(&once, ^{ m = [UEMenu new]; });
    return m;
}

- (void)installWhenReady {
    if (_win) return;
    UIWindowScene* scene = nil;
    for (UIScene* sc in UIApplication.sharedApplication.connectedScenes) {
        if ([sc isKindOfClass:UIWindowScene.class] && sc.activationState == UISceneActivationStateForegroundActive) {
            scene = (UIWindowScene*)sc; break;
        }
    }
    if (!scene && ++_tries < 8) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ [self installWhenReady]; });
        return;
    }
    [self build:scene];
}

- (UIColor*)accent { return [UIColor colorWithRed:0.20 green:0.52 blue:1.0 alpha:1]; }

- (void)build:(UIWindowScene*)scene {
    _win = scene ? [[UEPassWindow alloc] initWithWindowScene:scene]
                 : [[UEPassWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    _win.windowLevel = UIWindowLevelAlert + 100;
    _win.backgroundColor = UIColor.clearColor;
    UIViewController* root = [UIViewController new];
    root.view.backgroundColor = UIColor.clearColor;
    _win.rootViewController = root;
    _win.hidden = NO;
    CGRect B = _win.bounds;

    // ---- ปุ่มลอย ----
    _fab = [UIButton buttonWithType:UIButtonTypeCustom];
    _fab.frame = CGRectMake(B.size.width - 66, 130, 52, 52);
    _fab.layer.cornerRadius = 26;
    _fab.backgroundColor = [self accent];
    [_fab setTitle:@"UE" forState:UIControlStateNormal];
    [_fab setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    _fab.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightBold];
    _fab.layer.shadowColor = UIColor.blackColor.CGColor; _fab.layer.shadowOpacity = 0.35;
    _fab.layer.shadowRadius = 6; _fab.layer.shadowOffset = CGSizeMake(0, 3);
    [_fab addTarget:self action:@selector(toggle) forControlEvents:UIControlEventTouchUpInside];
    [_fab addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(panFab:)]];

    // ---- แผง ----
    CGFloat pw = MIN(340, B.size.width - 24), ph = MIN(480, B.size.height * 0.62);
    _panel = [[UIView alloc] initWithFrame:CGRectMake(0, 0, pw, ph)];
    _panel.overrideUserInterfaceStyle = UIUserInterfaceStyleDark;
    _panel.layer.shadowColor = UIColor.blackColor.CGColor; _panel.layer.shadowOpacity = 0.45;
    _panel.layer.shadowRadius = 16; _panel.layer.shadowOffset = CGSizeMake(0, 8);
    UIVisualEffectView* blur = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemChromeMaterialDark]];
    blur.frame = _panel.bounds; blur.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    blur.layer.cornerRadius = 18; blur.layer.masksToBounds = YES;
    [_panel addSubview:blur];

    UIView* hdr = [[UIView alloc] initWithFrame:CGRectMake(0, 0, pw, 44)];
    hdr.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    UILabel* title = [[UILabel alloc] initWithFrame:CGRectMake(16, 0, pw - 70, 44)];
    title.text = @"UE5 Dumper"; title.textColor = UIColor.whiteColor;
    title.font = [UIFont systemFontOfSize:16 weight:UIFontWeightBold];
    [hdr addSubview:title];
    UIView* grab = [[UIView alloc] initWithFrame:CGRectMake((pw - 36) / 2, 6, 36, 4)];
    grab.backgroundColor = [UIColor colorWithWhite:1 alpha:0.25]; grab.layer.cornerRadius = 2;
    grab.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin;
    [hdr addSubview:grab];
    UIButton* x = [UIButton buttonWithType:UIButtonTypeSystem];
    x.frame = CGRectMake(pw - 44, 0, 44, 44); x.autoresizingMask = UIViewAutoresizingFlexibleLeftMargin;
    [x setTitle:@"✕" forState:UIControlStateNormal]; [x setTitleColor:[UIColor colorWithWhite:1 alpha:0.7] forState:UIControlStateNormal];
    [x addTarget:self action:@selector(toggle) forControlEvents:UIControlEventTouchUpInside];
    [hdr addSubview:x];
    [hdr addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(panPanel:)]];
    [_panel addSubview:hdr];

    _stageLbl = [UILabel new]; _stageLbl.textColor = UIColor.whiteColor;
    _stageLbl.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold]; _stageLbl.numberOfLines = 2;
    _bar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    _bar.progressTintColor = [UIColor colorWithRed:0.3 green:0.9 blue:0.5 alpha:1];
    _bar.trackTintColor = [UIColor colorWithWhite:1 alpha:0.15];
    _infoLbl = [UILabel new]; _infoLbl.textColor = [UIColor colorWithWhite:1 alpha:0.6];
    _infoLbl.font = [UIFont monospacedDigitSystemFontOfSize:11 weight:UIFontWeightRegular]; _infoLbl.numberOfLines = 2;

    __weak UEMenu* ws = self;
    _runBtn = mkBtn(@"▶ เริ่มสแกน", [self accent], ^{ [ws onRun]; });
    UIColor* gray = [UIColor colorWithWhite:1 alpha:0.14];
    UIButton* copyB = mkBtn(@"คัดลอก log", gray, ^{ [ws onCopy]; });
    UIButton* expB  = mkBtn(@"ส่งออกไฟล์", gray, ^{ [ws onExport]; });
    UIButton* shB   = mkBtn(@"แชร์", gray, ^{ [ws onShare]; });
    UIStackView* row = [[UIStackView alloc] initWithArrangedSubviews:@[copyB, expB, shB]];
    row.axis = UILayoutConstraintAxisHorizontal; row.spacing = 8; row.distribution = UIStackViewDistributionFillEqually;

    _tv = [UITextView new];
    _tv.backgroundColor = [UIColor colorWithWhite:0 alpha:0.35]; _tv.layer.cornerRadius = 10;
    _tv.textColor = [UIColor colorWithRed:0.4 green:1 blue:0.55 alpha:1];
    _tv.font = [UIFont fontWithName:@"Menlo" size:9.5];
    _tv.editable = NO; _tv.selectable = YES;
    [_tv setContentHuggingPriority:1 forAxis:UILayoutConstraintAxisVertical];
    [_tv setContentCompressionResistancePriority:1 forAxis:UILayoutConstraintAxisVertical];
    [_tv.heightAnchor constraintGreaterThanOrEqualToConstant:70].active = YES;

    UIStackView* st = [[UIStackView alloc] initWithArrangedSubviews:@[_stageLbl, _bar, _infoLbl, _runBtn, row, _tv]];
    st.axis = UILayoutConstraintAxisVertical; st.spacing = 8;
    st.translatesAutoresizingMaskIntoConstraints = NO;
    [_panel addSubview:st];
    [NSLayoutConstraint activateConstraints:@[
        [st.topAnchor constraintEqualToAnchor:_panel.topAnchor constant:44],
        [st.leadingAnchor constraintEqualToAnchor:_panel.leadingAnchor constant:12],
        [st.trailingAnchor constraintEqualToAnchor:_panel.trailingAnchor constant:-12],
        [st.bottomAnchor constraintEqualToAnchor:_panel.bottomAnchor constant:-12]]];

    _panel.hidden = YES; _panel.alpha = 0;
    [root.view addSubview:_panel];
    [root.view addSubview:_fab];

    _timer = [NSTimer scheduledTimerWithTimeInterval:0.25 repeats:YES block:^(NSTimer* t) { [ws refresh]; }];
    [self refresh];
}

// ---------- layout / gestures ----------
- (UIEdgeInsets)safe { return _win.safeAreaInsets; }

- (CGPoint)clampCenter:(CGPoint)c forView:(UIView*)v {
    CGRect B = _win.bounds; UIEdgeInsets si = [self safe];
    CGFloat hw = v.bounds.size.width / 2, hh = v.bounds.size.height / 2;
    c.x = MAX(si.left + 6 + hw, MIN(c.x, B.size.width - si.right - 6 - hw));
    c.y = MAX(si.top + 6 + hh, MIN(c.y, B.size.height - si.bottom - 6 - hh));
    return c;
}

- (void)panFab:(UIPanGestureRecognizer*)g {
    UIView* v = g.view; UIView* sup = _win.rootViewController.view;
    CGPoint t = [g translationInView:sup];
    if (g.state == UIGestureRecognizerStateChanged) {
        v.center = CGPointMake(v.center.x + t.x, v.center.y + t.y);
        [g setTranslation:CGPointZero inView:sup];
    } else if (g.state == UIGestureRecognizerStateEnded || g.state == UIGestureRecognizerStateCancelled) {
        CGRect B = _win.bounds; UIEdgeInsets si = [self safe];
        CGPoint c = v.center;
        c.x = (c.x < B.size.width / 2) ? si.left + 6 + 26 : B.size.width - si.right - 6 - 26;
        c = [self clampCenter:c forView:v];
        [UIView animateWithDuration:0.4 delay:0 usingSpringWithDamping:0.75 initialSpringVelocity:0.4
                        options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ v.center = c; } completion:nil];
    }
}

- (void)panPanel:(UIPanGestureRecognizer*)g {
    UIView* sup = _win.rootViewController.view;
    CGPoint t = [g translationInView:sup];
    if (g.state == UIGestureRecognizerStateChanged) {
        _panel.center = CGPointMake(_panel.center.x + t.x, _panel.center.y + t.y);
        [g setTranslation:CGPointZero inView:sup];
    } else if (g.state == UIGestureRecognizerStateEnded || g.state == UIGestureRecognizerStateCancelled) {
        CGPoint c = [self clampCenter:_panel.center forView:_panel];
        UIView* p = _panel;
        [UIView animateWithDuration:0.35 delay:0 usingSpringWithDamping:0.8 initialSpringVelocity:0.3
                        options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ p.center = c; } completion:nil];
    }
}

- (void)placePanelNearFab {
    CGRect B = _win.bounds; UIEdgeInsets si = [self safe];
    CGSize s = _panel.bounds.size;
    CGFloat x = _fab.center.x - s.width / 2;
    x = MAX(si.left + 8, MIN(x, B.size.width - s.width - 8 - si.right));
    CGFloat y = CGRectGetMaxY(_fab.frame) + 10;
    if (y + s.height > B.size.height - si.bottom - 8) y = _fab.frame.origin.y - s.height - 10;
    y = MAX(si.top + 8, MIN(y, B.size.height - s.height - si.bottom - 8));
    _panel.transform = CGAffineTransformIdentity;
    _panel.frame = CGRectMake(x, y, s.width, s.height);
}

- (void)toggle {
    UIView* p = _panel;
    if (!_open) {
        [self placePanelNearFab];
        p.hidden = NO; p.alpha = 0; p.transform = CGAffineTransformMakeScale(0.88, 0.88);
        [UIView animateWithDuration:0.4 delay:0 usingSpringWithDamping:0.82 initialSpringVelocity:0.6
                        options:UIViewAnimationOptionBeginFromCurrentState
                     animations:^{ p.alpha = 1; p.transform = CGAffineTransformIdentity; } completion:nil];
    } else {
        [UIView animateWithDuration:0.22 delay:0 options:UIViewAnimationOptionCurveEaseIn
                     animations:^{ p.alpha = 0; p.transform = CGAffineTransformMakeScale(0.92, 0.92); }
                     completion:^(BOOL f) { p.hidden = YES; p.transform = CGAffineTransformIdentity; }];
    }
    _open = !_open;
}

// ---------- actions ----------
- (UIViewController*)topVC {
    UIViewController* t = _win.rootViewController;
    while (t.presentedViewController) t = t.presentedViewController;
    return t;
}
- (void)say:(NSString*)s { _toast = s; _toastUntil = CFAbsoluteTimeGetCurrent() + 3; [self refresh]; }

- (void)onRun {
    if (g_running) { g_cancel = true; L(@"-- กดหยุด --"); return; }
    g_running = true; g_finished = false; g_cancel = false;
    g_runT0 = CFAbsoluteTimeGetCurrent();
    stageBegin(@"เริ่ม...");
    [self refresh];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        runDump();
        dispatch_async(dispatch_get_main_queue(), ^{
            g_runDur = CFAbsoluteTimeGetCurrent() - g_runT0;
            g_finished = !g_cancel;
            g_running = false;
            [self refresh];
        });
    });
}

- (void)onCopy {
    NSString* all = logSnapshot();
    UIPasteboard.generalPasteboard.string = all;
    [self say:[NSString stringWithFormat:@"คัดลอกแล้ว %lu ตัวอักษร ✓", (unsigned long)all.length]];
}

- (void)onExport {
    NSArray<NSURL*>* urls = outputFiles();
    if (!urls.count) { [self say:@"ยังไม่มีไฟล์ — กดเริ่มสแกนก่อน"]; return; }
    UIDocumentPickerViewController* pk = [[UIDocumentPickerViewController alloc] initForExportingURLs:urls asCopy:YES];
    [[self topVC] presentViewController:pk animated:YES completion:nil];
}

- (void)onShare {
    NSArray<NSURL*>* urls = outputFiles();
    if (!urls.count) { [self say:@"ยังไม่มีไฟล์ — กดเริ่มสแกนก่อน"]; return; }
    UIActivityViewController* av = [[UIActivityViewController alloc] initWithActivityItems:urls applicationActivities:nil];
    av.popoverPresentationController.sourceView = _panel;
    av.popoverPresentationController.sourceRect = _panel.bounds;
    [[self topVC] presentViewController:av animated:YES completion:nil];
}

// ---------- refresh ----------
- (void)refresh {
    NSString* stage; double frac, t0;
    @synchronized([NSNull null]) { stage = g_stage; frac = g_frac; t0 = g_stageT0; }
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    bool running = g_running, done = g_finished;
    if (running) {
        double el = t0 > 0 ? now - t0 : 0;
        NSString* eta = (frac > 0.02) ? fmtT(el / frac - el) : @"กำลังคำนวณ...";
        _stageLbl.text = [NSString stringWithFormat:@"%@  (%d%%)", stage, (int)(frac * 100)];
        _bar.progress = (float)frac;
        _infoLbl.text = [NSString stringWithFormat:@"ผ่านไป %@  ·  เหลือประมาณ %@ (ขั้นนี้)", fmtT(now - g_runT0), eta];
        [_runBtn setTitle:@"■ หยุด" forState:UIControlStateNormal];
        _runBtn.backgroundColor = [UIColor colorWithRed:0.85 green:0.3 blue:0.25 alpha:1];
        [_fab setTitle:[NSString stringWithFormat:@"%d%%", (int)(frac * 100)] forState:UIControlStateNormal];
        _fab.backgroundColor = [UIColor colorWithRed:0.95 green:0.55 blue:0.15 alpha:1];
    } else {
        _stageLbl.text = done ? @"เสร็จแล้ว ✓" : @"พร้อมสแกน";
        _bar.progress = done ? 1 : 0;
        _infoLbl.text = done ? [NSString stringWithFormat:@"ใช้เวลาทั้งหมด %@  ·  กด “ส่งออกไฟล์” เพื่อบันทึกลง Files", fmtT(g_runDur)]
                             : @"เข้าเกมจนถึงหน้าเล่นจริงก่อน แล้วกด เริ่มสแกน";
        [_runBtn setTitle:@"▶ เริ่มสแกน" forState:UIControlStateNormal];
        _runBtn.backgroundColor = [self accent];
        [_fab setTitle:@"UE" forState:UIControlStateNormal];
        _fab.backgroundColor = done ? [UIColor colorWithRed:0.2 green:0.7 blue:0.4 alpha:1] : [self accent];
    }
    if (_toast && now < _toastUntil) _infoLbl.text = _toast;
    if (_open) {
        NSString* all = logSnapshot();
        if (all.length != _lastLen) {
            _lastLen = all.length;
            NSString* tail = all.length > 12000 ? [all substringFromIndex:all.length - 12000] : all;
            _tv.text = tail;
            if (running) [_tv scrollRangeToVisible:NSMakeRange(tail.length, 0)];
        }
    }
}
@end

// =====================================================================
//  ENTRY
// =====================================================================
__attribute__((constructor))
static void entry(void) {
    @autoreleasepool {
        g_lock = [NSObject new];
        g_log = [NSMutableString new];
        g_docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        g_base = (uintptr_t)_dyld_get_image_header(0);
        g_slide = _dyld_get_image_vmaddr_slide(0);
        L(@"UE5 Dumper v2 loaded  ->  %@", g_docs);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{ [[UEMenu shared] installWhenReady]; });
    }
}
