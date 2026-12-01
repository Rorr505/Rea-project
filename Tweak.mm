// dumper.mm — 在 __DATA 段内扫描 GUObjectArray 结构（不依赖任何硬编码偏移）
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach/mach.h>
#include <string>
#include <vector>
#include <map>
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
    if (g_out) { @synchronized(g_out) { [g_out appendString:s]; [g_out appendString:@"\n"]; } }
}


// ---- 进度 / ETA ----
static NSString* g_stage = @"เตรียมพร้อม";
static volatile double g_frac = 0;
static CFAbsoluteTime g_stageT0 = 0;
static void stageBegin(NSString* name) {
    @synchronized([NSNull null]) { g_stage = [name copy]; g_frac = 0; g_stageT0 = CFAbsoluteTimeGetCurrent(); }
}
static void stageProg(double f) { g_frac = f < 0 ? 0 : (f > 1 ? 1 : f); }
static double totalRW(vm_size_t minSize, vm_size_t maxSize) {
    double t = 0; vm_address_t a = 0;
    while (true) {
        vm_size_t sz = 0; vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t c = VM_REGION_BASIC_INFO_COUNT_64; mach_port_t o;
        if (vm_region_64(mach_task_self(), &a, &sz, VM_REGION_BASIC_INFO_64,
                         (vm_region_info_t)&info, &c, &o) != KERN_SUCCESS) break;
        if ((info.protection & VM_PROT_READ) && (info.protection & VM_PROT_WRITE) && sz >= minSize && sz <= maxSize) t += sz;
        a += sz;
    }
    return t;
}

static inline bool sr(uintptr_t a, void* d, size_t n) {
    if (!a || a < 0x100000000ULL || (a >> 48) != 0) return false;
    vm_size_t got = 0;
    return vm_read_overwrite(mach_task_self(), (vm_address_t)a, (vm_size_t)n,
                             (vm_address_t)d, &got) == KERN_SUCCESS && got == (vm_size_t)n;
}
template <class T> static inline bool rd(uintptr_t a, T& v) { return sr(a, &v, sizeof(T)); }
static inline bool isHeap(uintptr_t v) { return v > 0x100000000ULL && (v >> 48) == 0 && (v & 7) == 0; }


// ---- 回退: chunk 表被加密时, 直接在内存里找 FUObjectItem 数组 ----
// 特征: 以 stride 排列的连续 item, 其 Object 指针指向的 UObject 的 +0xC InternalIndex 依次 +1
// 不要求从 index 0 开始 (item0 可能是空的), 用投票反推 chunk 起始地址
static std::vector<std::unordered_map<uintptr_t,int>> scanVotes(uint32_t nChunks, uint64_t stride, uint32_t maxElems) {
    std::vector<std::unordered_map<uintptr_t,int>> votes(nChunks);
    long nHeap4 = 0, nDeref = 0, nCons = 0, nRegions = 0;
    double total = totalRW(0x1000, 0x40000000), done = 0;
    vm_address_t addr = 0;
    while (true) {
        vm_size_t size = 0; vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64; mach_port_t obj;
        if (vm_region_64(mach_task_self(), &addr, &size, VM_REGION_BASIC_INFO_64,
                         (vm_region_info_t)&info, &cnt, &obj) != KERN_SUCCESS) break;
        bool ok = (info.protection & VM_PROT_READ) && (info.protection & VM_PROT_WRITE);
        if (ok && size >= 0x1000 && size <= (vm_size_t)0x40000000) {
            nRegions++;
            std::vector<uint8_t> buf;
            for (vm_size_t off = 0; off < size; off += (4u << 20)) {
                size_t n = (size_t)std::min<vm_size_t>(4u << 20, size - off);
                buf.assign(n, 0);
                done += n; stageProg(total > 0 ? done / total : 0);
                vm_size_t got = 0;
                if (vm_read_overwrite(mach_task_self(), (vm_address_t)(addr + off), n,
                                      (vm_address_t)buf.data(), &got) != KERN_SUCCESS) continue;
                for (size_t i = 0; i + stride * 4 <= n; i += 8) {
                    uintptr_t o[4]; bool good = true;
                    for (int k = 0; k < 4; k++) {
                        o[k] = *(uintptr_t*)(buf.data() + i + k * stride);
                        if (!isHeap(o[k])) { good = false; break; }
                    }
                    if (!good) continue;
                    nHeap4++;
                    uint32_t idx[4]; bool d = true;
                    for (int k = 0; k < 4; k++) {
                        uint8_t b[0x14];
                        if (!sr(o[k], b, sizeof b)) { d = false; break; }
                        idx[k] = *(uint32_t*)(b + 0xC);
                    }
                    if (!d) continue;
                    nDeref++;
                    if (idx[0] >= maxElems) continue;
                    if (idx[1] != idx[0] + 1 || idx[2] != idx[0] + 2 || idx[3] != idx[0] + 3) continue;
                    nCons++;
                    uint32_t ci = idx[0] >> 16;
                    if (ci >= nChunks) continue;
                    uintptr_t start = (uintptr_t)(addr + off + i) - (uintptr_t)(idx[0] & 0xFFFF) * stride;
                    votes[ci][start]++;
                }
            }
        }
        addr += size;
    }
    L(@"scan stride 0x%llx: regions=%ld heap4=%ld deref=%ld consecutive=%ld",
      (unsigned long long)stride, nRegions, nHeap4, nDeref, nCons);
    return votes;
}

// 用 chunk 表里被加密的值(e0,e1)和扫描候选互相验证: 同一把 key 下 ADD 或 XOR 关系必须同时成立
static bool resolveChunks(std::vector<std::unordered_map<uintptr_t,int>>& votes, uint64_t stride,
                          uintptr_t tbl, uintptr_t e0, uintptr_t e1, uint32_t nChunks,
                          std::vector<uintptr_t>& out) {
    typedef std::vector<std::pair<uintptr_t,int>> PV;
    auto top = [&](uint32_t c, int minV, size_t maxN) {
        PV v;
        for (auto& kv : votes[c]) if (kv.second >= minV) v.push_back(kv);
        std::sort(v.begin(), v.end(), [](const std::pair<uintptr_t,int>& a, const std::pair<uintptr_t,int>& b){ return a.second > b.second; });
        if (v.size() > maxN) v.resize(maxN);
        return v;
    };
    for (uint32_t c = 0; c < nChunks && c < 2; c++) {
        PV t = top(c, 3, 5);
        for (auto& kv : t) L(@"  stride 0x%llx chunk[%u] cand %p votes=%d", (unsigned long long)stride, c, (void*)kv.first, kv.second);
        if (t.empty()) L(@"  stride 0x%llx chunk[%u] 无候选", (unsigned long long)stride, c);
    }
    if (nChunks >= 2 && e0 && e1) {
        PV t0 = top(0, 20, 400), t1 = top(1, 3, 400);
        for (auto& a : t0) for (auto& b : t1) {
            int mode = 0; uintptr_t K = 0;
            if ((uintptr_t)(b.first - a.first) == (uintptr_t)(e1 - e0)) { mode = 1; K = e0 - a.first; }
            else if ((a.first ^ b.first) == (e0 ^ e1)) { mode = 2; K = e0 ^ a.first; }
            if (!mode) continue;
            L(@"!!! KEY FOUND mode=%s K=0x%llx  chunk0=%p chunk1=%p (votes %d / %d)",
              mode == 1 ? "ADD(enc=real+K)" : "XOR(enc=real^K)", (unsigned long long)K,
              (void*)a.first, (void*)b.first, a.second, b.second);
            for (uint32_t c = 0; c < nChunks; c++) {
                uintptr_t e = 0;
                if (!rd(tbl + (uintptr_t)c * 8, e)) { out[c] = 0; continue; }
                out[c] = mode == 1 ? e - K : (e ^ K);
            }
            return true;
        }
        L(@"  stride 0x%llx: ADD/XOR 关系都不成立", (unsigned long long)stride);
    }
    PV t0 = top(0, 30000, 1);
    if (!t0.empty()) { out[0] = t0[0].first; L(@"  只有 chunk0 高票候选, 直接采用 %p", (void*)out[0]); return true; }
    return false;
}


static void hexDump(const char* tag, uintptr_t a, size_t n) {
    std::vector<uint8_t> b(n, 0);
    if (!sr(a, b.data(), n)) { L(@"%s @%p 不可读", tag, (void*)a); return; }
    for (size_t o = 0; o < n; o += 0x18) {
        NSMutableString* hx = [NSMutableString string];
        for (size_t j = o; j < o + 0x18 && j < n; j++) [hx appendFormat:@"%02x ", b[j]];
        L(@"%s %p: %@", tag, (void*)(a + o), hx);
    }
}
// 不解引用指针, 只看结构: 以 0x18 为间隔, qword0 非 0 且 +0x14 的 dword 为 0, 找很长的连续段
static void patternScan(void) {
    stageBegin(@"สแกนโครงสร้าง (pattern)");
    double pTotal = totalRW(0x100000, 0x20000000), pDone = 0;
    struct Run { uintptr_t start; int len; };
    std::vector<Run> runs;
    vm_address_t addr = 0;
    while (true) {
        vm_size_t size = 0; vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64; mach_port_t obj;
        if (vm_region_64(mach_task_self(), &addr, &size, VM_REGION_BASIC_INFO_64,
                         (vm_region_info_t)&info, &cnt, &obj) != KERN_SUCCESS) break;
        bool ok = (info.protection & VM_PROT_READ) && (info.protection & VM_PROT_WRITE);
        if (ok && size >= 0x100000 && size <= (vm_size_t)0x20000000) {
            pDone += size; stageProg(pTotal > 0 ? pDone / pTotal : 0);
            std::vector<uint8_t> buf(size, 0);
            vm_size_t got = 0;
            if (vm_read_overwrite(mach_task_self(), addr, size, (vm_address_t)buf.data(), &got) == KERN_SUCCESS) {
                size_t nq = size / 8;
                std::vector<int> run(nq + 8, 0);
                auto cond = [&](size_t q) -> bool {
                    if (q + 3 >= nq) return false;
                    uint64_t q0 = *(uint64_t*)(buf.data() + q * 8);
                    uint32_t pad = *(uint32_t*)(buf.data() + q * 8 + 0x14);
                    return q0 != 0 && pad == 0;
                };
                for (size_t q = nq; q-- > 0; ) {
                    if (cond(q)) run[q] = 1 + ((q + 3 < nq) ? run[q + 3] : 0);
                }
                for (size_t q = 0; q < nq; q++) {
                    if (run[q] >= 1000 && (q < 3 || run[q - 3] == 0))
                        runs.push_back({(uintptr_t)addr + q * 8, run[q]});
                }
            }
        }
        addr += size;
    }
    std::sort(runs.begin(), runs.end(), [](const Run& a, const Run& b){ return a.len > b.len; });
    L(@"patternScan: %zu runs(>=1000)", runs.size());
    for (size_t i = 0; i < runs.size() && i < 8; i++) {
        L(@"run#%zu start=%p len=%d", i, (void*)runs[i].start, runs[i].len);
        hexDump("  it", runs[i].start, 0x18 * 4);
        hexDump("  it", runs[i].start + 0x18 * 1000, 0x18 * 2);
    }
}

// ---- 不依赖 GUObjectArray: 直接在 heap 里找 UObject ----
static void imageRange(uintptr_t& lo, uintptr_t& hi) {
    const struct mach_header_64* mh = (const struct mach_header_64*)_dyld_get_image_header(0);
    intptr_t slide = _dyld_get_image_vmaddr_slide(0);
    lo = (uintptr_t)-1; hi = 0;
    const uint8_t* p = (const uint8_t*)(mh + 1);
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command* lc = (const struct load_command*)p;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64* sg = (const struct segment_command_64*)lc;
            if (sg->vmsize && strcmp(sg->segname, "__PAGEZERO") != 0) {
                uintptr_t a = (uintptr_t)(sg->vmaddr + slide), b = a + (uintptr_t)sg->vmsize;
                if (a < lo) lo = a;
                if (b > hi) hi = b;
            }
        }
        p += lc->cmdsize;
    }
}

// UObjectBase: +0 vtable(在 image 内) +8 flags +0xC InternalIndex +0x10 ClassPrivate +0x18 Name +0x20 Outer
static std::unordered_map<uint32_t, uintptr_t> heapScanObjects(uintptr_t imgLo, uintptr_t imgHi, uint32_t maxElems) {
    std::unordered_map<uint32_t, uintptr_t> res;
    long nVt = 0, nCand = 0, nDup = 0;
    const vm_size_t STEP = 4u << 20;
    double total = totalRW(0x1000, 0x40000000), done = 0;
    vm_address_t addr = 0;
    while (true) {
        vm_size_t size = 0; vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64; mach_port_t obj;
        if (vm_region_64(mach_task_self(), &addr, &size, VM_REGION_BASIC_INFO_64,
                         (vm_region_info_t)&info, &cnt, &obj) != KERN_SUCCESS) break;
        bool ok = (info.protection & VM_PROT_READ) && (info.protection & VM_PROT_WRITE);
        if (ok && size >= 0x1000 && size <= (vm_size_t)0x40000000) {
            std::vector<uint8_t> buf;
            for (vm_size_t off = 0; off < size; off += STEP) {
                size_t n = (size_t)std::min<vm_size_t>(STEP + 0x40, size - off);
                size_t lim = (off + STEP < size) ? (size_t)STEP : n;
                buf.assign(n, 0);
                done += std::min<vm_size_t>(STEP, size - off); stageProg(total > 0 ? done / total : 0);
                vm_size_t got = 0;
                if (vm_read_overwrite(mach_task_self(), (vm_address_t)(addr + off), n,
                                      (vm_address_t)buf.data(), &got) != KERN_SUCCESS) continue;
                for (size_t i = 0; i + 0x28 <= n && i < lim; i += 8) {
                    uint64_t v = *(uint64_t*)(buf.data() + i);
                    if (v < imgLo || v >= imgHi || (v & 7)) continue;
                    uint32_t idx = *(uint32_t*)(buf.data() + i + 0xC);
                    if (idx >= maxElems) continue;
                    uint64_t cls = *(uint64_t*)(buf.data() + i + 0x10);
                    if (!isHeap(cls)) continue;
                    uint64_t outer = *(uint64_t*)(buf.data() + i + 0x20);
                    if (outer && !isHeap(outer)) continue;
                    uint32_t nm = *(uint32_t*)(buf.data() + i + 0x18), nn = *(uint32_t*)(buf.data() + i + 0x1C);
                    if (nm >= 0x4000000 || nn > 0x100000) continue;
                    nVt++;
                    uint8_t cb[0x20];
                    if (!sr((uintptr_t)cls, cb, sizeof cb)) continue;
                    uint64_t cv = *(uint64_t*)cb;
                    if (cv < imgLo || cv >= imgHi || (cv & 7)) continue;
                    if (*(uint32_t*)(cb + 0xC) >= maxElems) continue;
                    nCand++;
                    uintptr_t self = (uintptr_t)(addr + off + i);
                    auto it = res.find(idx);
                    if (it == res.end()) res[idx] = self; else nDup++;
                }
            }
        }
        addr += size;
    }
    L(@"heapScan: vtable+layout=%ld  validClass=%ld  uniqueIdx=%zu  dupIdx=%ld", nVt, nCand, res.size(), nDup);
    return res;
}

// 反查: 内存里哪里有 "按 index 顺序排列的 UObject 指针数组" (即真正的 chunk), 并推测 chunk 指针的加密方式
static void findItemArray(const std::unordered_map<uint32_t, uintptr_t>& m, uintptr_t e0) {
    std::unordered_map<uintptr_t, uint32_t> a2i;
    a2i.reserve(m.size() * 2);
    for (auto& kv : m) a2i[kv.second] = kv.first;
    const uint64_t strides[3] = {0x10, 0x18, 0x20};
    std::unordered_map<uintptr_t, int> votes[3];
    const vm_size_t STEP = 4u << 20;
    double total = totalRW(0x1000, 0x40000000), done = 0;
    vm_address_t addr = 0;
    while (true) {
        vm_size_t size = 0; vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64; mach_port_t obj;
        if (vm_region_64(mach_task_self(), &addr, &size, VM_REGION_BASIC_INFO_64,
                         (vm_region_info_t)&info, &cnt, &obj) != KERN_SUCCESS) break;
        bool ok = (info.protection & VM_PROT_READ) && (info.protection & VM_PROT_WRITE);
        if (ok && size >= 0x1000 && size <= (vm_size_t)0x40000000) {
            std::vector<uint8_t> buf;
            for (vm_size_t off = 0; off < size; off += STEP) {
                size_t n = (size_t)std::min<vm_size_t>(STEP + 0x80, size - off);
                size_t lim = (off + STEP < size) ? (size_t)STEP : n;
                buf.assign(n, 0);
                done += std::min<vm_size_t>(STEP, size - off); stageProg(total > 0 ? done / total : 0);
                vm_size_t got = 0;
                if (vm_read_overwrite(mach_task_self(), (vm_address_t)(addr + off), n,
                                      (vm_address_t)buf.data(), &got) != KERN_SUCCESS) continue;
                for (size_t i = 0; i + 8 <= n && i < lim; i += 8) {
                    uint64_t q = *(uint64_t*)(buf.data() + i);
                    if (!isHeap(q)) continue;
                    auto it = a2i.find((uintptr_t)q);
                    if (it == a2i.end()) continue;
                    uint32_t k = it->second;
                    for (int s = 0; s < 3; s++) {
                        if (i + strides[s] + 8 > n) continue;
                        uint64_t q2 = *(uint64_t*)(buf.data() + i + strides[s]);
                        auto it2 = a2i.find((uintptr_t)q2);
                        if (it2 == a2i.end() || it2->second != k + 1) continue;
                        uintptr_t start = (uintptr_t)(addr + off + i) - (uintptr_t)(k & 0xFFFF) * strides[s];
                        votes[s][start]++;
                    }
                }
            }
        }
        addr += size;
    }
    for (int s = 0; s < 3; s++) {
        std::vector<std::pair<uintptr_t,int>> v(votes[s].begin(), votes[s].end());
        std::sort(v.begin(), v.end(), [](const std::pair<uintptr_t,int>& a, const std::pair<uintptr_t,int>& b){ return a.second > b.second; });
        for (size_t i = 0; i < v.size() && i < 3; i++) {
            L(@"itemArray stride 0x%llx cand %p votes=%d", (unsigned long long)strides[s], (void*)v[i].first, v[i].second);
            if (i == 0 && v[i].second >= 100)
                L(@"   e0=%p  ADD K=%p  XOR K=%p", (void*)e0, (void*)(e0 - v[i].first), (void*)(e0 ^ v[i].first));
        }
        if (v.empty()) L(@"itemArray stride 0x%llx: 无", (unsigned long long)strides[s]);
    }
}

// 诊断: 找 "指向自己" 的对象 (UClass "Class" 的 ClassPrivate 指向自己), 统计出现在哪个偏移, 以此确认 UObject 布局
static void layoutProbe(uintptr_t imgLo, uintptr_t imgHi) {
    std::map<int, long> cnt;
    std::map<int, std::vector<uintptr_t>> samples;
    long nVt = 0;
    const vm_size_t STEP = 4u << 20;
    double total = totalRW(0x1000, 0x40000000), done = 0;
    vm_address_t addr = 0;
    while (true) {
        vm_size_t size = 0; vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t cnt_ = VM_REGION_BASIC_INFO_COUNT_64; mach_port_t obj;
        if (vm_region_64(mach_task_self(), &addr, &size, VM_REGION_BASIC_INFO_64,
                         (vm_region_info_t)&info, &cnt_, &obj) != KERN_SUCCESS) break;
        bool ok = (info.protection & VM_PROT_READ) && (info.protection & VM_PROT_WRITE);
        if (ok && size >= 0x1000 && size <= (vm_size_t)0x40000000) {
            std::vector<uint8_t> buf;
            for (vm_size_t off = 0; off < size; off += STEP) {
                size_t n = (size_t)std::min<vm_size_t>(STEP + 0x60, size - off);
                size_t lim = (off + STEP < size) ? (size_t)STEP : n;
                buf.assign(n, 0);
                done += std::min<vm_size_t>(STEP, size - off); stageProg(total > 0 ? done / total : 0);
                vm_size_t got = 0;
                if (vm_read_overwrite(mach_task_self(), (vm_address_t)(addr + off), n,
                                      (vm_address_t)buf.data(), &got) != KERN_SUCCESS) continue;
                for (size_t i = 0; i + 0x48 <= n && i < lim; i += 8) {
                    uint64_t v = *(uint64_t*)(buf.data() + i);
                    if (v < imgLo || v >= imgHi || (v & 7)) continue;
                    nVt++;
                    uintptr_t self = (uintptr_t)(addr + off + i);
                    for (int o = 8; o <= 0x40; o += 8) {
                        if (*(uint64_t*)(buf.data() + i + o) == self) {
                            cnt[o]++;
                            if (samples[o].size() < 3) samples[o].push_back(self);
                        }
                    }
                }
            }
        }
        addr += size;
    }
    L(@"layoutProbe: objects with image-vtable = %ld", nVt);
    for (auto& kv : cnt) {
        L(@"  self-ptr at +0x%x : %ld hits", kv.first, kv.second);
        if (kv.second <= 40)
            for (uintptr_t a : samples[kv.first]) hexDump("   smp", a, 0x60);
    }
}

// ---- 在内存里找 chunk 指针的加密 key ----
// 假设: enc = f(real, K), real 是页对齐的堆地址 (0x1_xxxx_xxxx), K 是存在内存某处的 64 位全局值
struct KeyHit { int mode; uint64_t K; uint64_t R; uint64_t stride; int score; uintptr_t where; };
static int chunkScore(uintptr_t R, uint64_t stride, uintptr_t imgLo, uintptr_t imgHi) {
    uint8_t b[0x20 * 16];
    if (!sr(R, b, (size_t)(stride * 16))) return -1;
    int ok = 0;
    for (int k = 0; k < 16; k++) {
        uint64_t o = *(uint64_t*)(b + k * stride);
        if (!isHeap(o)) continue;
        uintptr_t vt = 0;
        if (!rd((uintptr_t)o, vt)) continue;
        if (vt >= imgLo && vt < imgHi) ok++;
    }
    return ok;
}
static uint64_t keyApply(int mode, uint64_t e, uint64_t K) {
    switch (mode) { case 0: return e ^ K; case 1: return e - K; case 2: return e + K; default: return K - e; }
}
static std::vector<KeyHit> tryKeys(uint64_t e0, uint64_t e1, uintptr_t imgLo, uintptr_t imgHi, bool allRW) {
    std::vector<KeyHit> hits;
    const vm_size_t STEP = 4u << 20;
    const uint64_t strides[3] = {0x10, 0x18, 0x20};
    double total = allRW ? totalRW(0x1000, 0x40000000) : (double)(imgHi - imgLo), done = 0;
    vm_address_t addr = 0;
    while (hits.size() < 20) {
        vm_size_t size = 0; vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64; mach_port_t obj;
        if (vm_region_64(mach_task_self(), &addr, &size, VM_REGION_BASIC_INFO_64,
                         (vm_region_info_t)&info, &cnt, &obj) != KERN_SUCCESS) break;
        bool readable = (info.protection & VM_PROT_READ);
        bool rw = readable && (info.protection & VM_PROT_WRITE);
        bool inImg = (addr < imgHi && addr + size > imgLo);
        bool want = allRW ? (rw && size >= 0x1000 && size <= (vm_size_t)0x40000000) : (readable && inImg);
        if (want) {
            std::vector<uint8_t> buf;
            for (vm_size_t off = 0; off < size && hits.size() < 20; off += STEP) {
                size_t n = (size_t)std::min<vm_size_t>(STEP, size - off);
                buf.assign(n, 0);
                done += n; stageProg(total > 0 ? done / total : 0);
                vm_size_t got = 0;
                if (vm_read_overwrite(mach_task_self(), (vm_address_t)(addr + off), n,
                                      (vm_address_t)buf.data(), &got) != KERN_SUCCESS) continue;
                for (size_t i = 0; i + 8 <= n; i += 8) {
                    uint64_t K = *(uint64_t*)(buf.data() + i);
                    uint64_t lo = K & 0xFFF;
                    for (int mode = 0; mode < 4; mode++) {
                        uint64_t need = (mode == 2) ? ((0 - e0) & 0xFFF) : (e0 & 0xFFF);
                        if (lo != need) continue;
                        uint64_t R = keyApply(mode, e0, K);
                        uint64_t hi32 = R >> 32;
                        if (hi32 < 1 || hi32 > 3) continue;
                        for (int s = 0; s < 3; s++) {
                            int sc = chunkScore((uintptr_t)R, strides[s], imgLo, imgHi);
                            if (sc >= 10) {
                                KeyHit h = {mode, K, R, strides[s], sc, (uintptr_t)(addr + off + i)};
                                hits.push_back(h);
                                L(@"KEYCAND mode=%d(%s) K=0x%llx R=%p stride=0x%llx score=%d  K@%p",
                                  mode, mode == 0 ? "xor" : mode == 1 ? "e-K" : mode == 2 ? "e+K" : "K-e",
                                  (unsigned long long)K, (void*)R, (unsigned long long)strides[s], sc, (void*)h.where);
                            }
                        }
                    }
                }
            }
        }
        addr += size;
    }
    return hits;
}

// ---- 找到游戏自己读取 GUObjectArray.Objects 的代码, dump 出来看解密过程 ----
static void textXrefs(uintptr_t target) {
    const struct mach_header_64* mh = (const struct mach_header_64*)_dyld_get_image_header(0);
    intptr_t slide = _dyld_get_image_vmaddr_slide(0);
    uintptr_t tl = 0, th = 0;
    const uint8_t* p = (const uint8_t*)(mh + 1);
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command* lc = (const struct load_command*)p;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64* sg = (const struct segment_command_64*)lc;
            if (strcmp(sg->segname, "__TEXT") == 0) { tl = (uintptr_t)(sg->vmaddr + slide); th = tl + (uintptr_t)sg->vmsize; }
        }
        p += lc->cmdsize;
    }
    if (!tl) { L(@"textXrefs: 没找到 __TEXT"); return; }
    const uint32_t* ins = (const uint32_t*)tl;
    size_t n = (th - tl) / 4;
    uintptr_t page = target & ~(uintptr_t)0xFFF;
    uintptr_t want = target + 0x10;           // Objects 指针 (chunk 表)
    int shown = 0, total = 0;
    stageBegin(@"หาโค้ดที่อ่าน GUObjectArray");
    for (size_t i = 0; i + 40 < n && shown < 6; i++) {
        if ((i & 0xFFFFF) == 0) stageProg((double)i / n);
        uint32_t w = ins[i];
        if ((w & 0x9F000000) != 0x90000000) continue;           // ADRP
        uint32_t rdreg = w & 31;
        int64_t imm = (int64_t)(((w >> 5) & 0x7FFFF) << 2 | ((w >> 29) & 3));
        if (imm & 0x100000) imm |= ~(int64_t)0x1FFFFF;
        uintptr_t pc = tl + i * 4;
        uintptr_t tp = (uintptr_t)(((int64_t)(pc & ~(uintptr_t)0xFFF)) + (imm << 12));
        if (tp != page) continue;
        for (int j = 1; j <= 6; j++) {
            uint32_t w2 = ins[i + j];
            uintptr_t a = 0; bool hit = false;
            if ((w2 & 0xFF800000) == 0x91000000 && ((w2 >> 5) & 31) == rdreg) {   // ADD Xd, Xn, #imm
                uint32_t im = (w2 >> 10) & 0xFFF; if ((w2 >> 22) & 1) im <<= 12;
                a = page + im; hit = true;
            } else if ((w2 & 0xFFC00000) == 0xF9400000 && ((w2 >> 5) & 31) == rdreg) { // LDR Xt, [Xn, #imm]
                a = page + (((w2 >> 10) & 0xFFF) << 3); hit = true;
            }
            if (hit && a == want) {
                total++;
                L(@"xref#%d  code@%p (image+0x%lx)  accesses Objects(+0x10)", shown, (void*)pc, (unsigned long)(pc - (uintptr_t)mh));
                for (int r = -4; r < 32; r += 6) {
                    NSMutableString* hx = [NSMutableString string];
                    for (int c = 0; c < 6 && r + c < 32; c++) [hx appendFormat:@"%08x ", ins[i + r + c]];
                    L(@"   %@", hx);
                }
                shown++;
                break;
            }
        }
    }
    L(@"textXrefs: 命中 %d 处 (最多显示 6)", total);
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

        stageBegin(@"อ่าน __DATA");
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
            off += chunk; stageProg((double)off / sz);
        }

        stageBegin(@"หา GUObjectArray");
        std::string best;
        uintptr_t bP = 0, bObjs = 0;
        uint32_t bMx = 0, bNm = 0, bMc = 0, bNc = 0; (void)bMx; (void)bMc;
        int hits = 0;
        for (size_t off = 0; off + 0x38 <= sz; off += 8) {
            if ((off & 0xFFFF) == 0) stageProg((double)off / sz);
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
        hexDump("pre ", bP - 0x90, 0x90);
        hexDump("post", bP + 0x38, 0xC0);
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
        std::unordered_map<uint32_t, uintptr_t> objMap; bool useMap = false;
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
                uintptr_t e0 = 0, e1 = 0;
                rd(bObjs, e0); if (bNc >= 2) rd(bObjs + 8, e1);
                L(@"chunk table enc: e0=%p e1=%p", (void*)e0, (void*)e1);
                uintptr_t imgLo, imgHi; imageRange(imgLo, imgHi);
                L(@"image range %p - %p", (void*)imgLo, (void*)imgHi);
                stageBegin(@"หา key ใน image data");
                std::vector<KeyHit> kh = tryKeys(e0, e1, imgLo, imgHi, false);
                if (kh.empty()) {
                    stageBegin(@"หา key ใน heap ทั้งหมด");
                    kh = tryKeys(e0, e1, imgLo, imgHi, true);
                }
                if (kh.empty()) {
                    L(@"!! 没找到 key (XOR/ADD/SUB 全局值假设不成立) -> dump 解密代码");
                    textXrefs(bP);
                } else {
                    std::sort(kh.begin(), kh.end(), [](const KeyHit& a, const KeyHit& b){ return a.score > b.score; });
                    KeyHit h = kh[0];
                    stride = h.stride;
                    L(@"采用 key: mode=%d K=0x%llx stride=0x%llx score=%d", h.mode, (unsigned long long)h.K, (unsigned long long)h.stride, h.score);
                    for (uint32_t c = 0; c < bNc; c++) {
                        uintptr_t e = 0;
                        if (!rd(bObjs + (uintptr_t)c * 8, e)) continue;
                        uintptr_t R = (uintptr_t)keyApply(h.mode, e, h.K);
                        int sc = chunkScore(R, stride, imgLo, imgHi);
                        L(@"chunk[%u] enc=%p -> %p (score %d)", c, (void*)e, (void*)R, sc);
                        chunks[c] = R;
                    }
                }
            }
        }
        L(@"---- OBJECTS ----");
        stageBegin(@"ดึง objects");
        for (uint32_t i = 0; i < bNm; i++) {
            uint32_t ci = i >> 16, ii = i & 0xFFFF;
            if ((i & 0x3FF) == 0) stageProg((double)i / bNm);
            uintptr_t o = 0;
            if (useMap) {
                auto it = objMap.find(i);
                if (it == objMap.end()) continue;
                o = it->second;
            } else {
                if ((int32_t)ci >= (int32_t)bNc) break;
                uintptr_t chunk = chunks[ci];
                if (!chunk) continue;
                if (!rd(chunk + (uintptr_t)ii * stride, o) || !o) continue;
            }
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
        stageProg(1);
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

static NSString* g_path = nil;
static UITextView* g_tv; static UILabel* g_stageLbl; static UILabel* g_infoLbl; static UIProgressView* g_bar;
static NSTimer* g_timer; static bool g_done = false; static CFAbsoluteTime g_runT0 = 0;
static NSUInteger g_lastLen = 0;
static NSString* g_toast = nil; static CFAbsoluteTime g_toastUntil = 0;

static NSString* fmtT(double s) {
    if (!isfinite(s) || s < 0) return @"--";
    int t = (int)(s + 0.5);
    return t >= 60 ? [NSString stringWithFormat:@"%d นาที %02d วิ", t / 60, t % 60]
                   : [NSString stringWithFormat:@"%d วิ", t];
}
static NSString* logSnapshot(void) { @synchronized(g_out) { return [g_out copy]; } }

static void refreshUI(void) {
    NSString* stage; double frac, t0;
    @synchronized([NSNull null]) { stage = g_stage; frac = g_frac; t0 = g_stageT0; }
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    double total = now - g_runT0;
    if (g_done) {
        g_stageLbl.text = @"เสร็จแล้ว ✓";
        g_bar.progress = 1;
        g_infoLbl.text = [NSString stringWithFormat:@"100%%  ·  ใช้เวลาทั้งหมด %@", fmtT(total)];
    } else {
        double el = t0 > 0 ? now - t0 : 0;
        NSString* eta = (frac > 0.02) ? fmtT(el / frac - el) : @"กำลังคำนวณ...";
        g_stageLbl.text = [NSString stringWithFormat:@"%@  (%d%%)", stage, (int)(frac * 100)];
        g_bar.progress = (float)frac;
        g_infoLbl.text = [NSString stringWithFormat:@"ผ่านไป %@  ·  เหลือประมาณ %@ (ขั้นนี้)", fmtT(total), eta];
    }
    if (g_toast && now < g_toastUntil) g_infoLbl.text = g_toast;
    NSString* all = logSnapshot();
    if (all.length != g_lastLen) {
        g_lastLen = all.length;
        NSString* tail = all.length > 20000 ? [all substringFromIndex:all.length - 20000] : all;
        g_tv.text = tail;
        if (!g_done) [g_tv scrollRangeToVisible:NSMakeRange(tail.length, 0)];
    }
}

static UIButton* mkBtn(NSString* title, void (^act)(void)) {
    UIButton* b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont boldSystemFontOfSize:14];
    b.backgroundColor = [UIColor colorWithWhite:0.18 alpha:1];
    b.layer.cornerRadius = 8;
    [b addAction:[UIAction actionWithHandler:^(UIAction* a) { act(); }] forControlEvents:UIControlEventTouchUpInside];
    return b;
}

static void showLivePanel(void) {
    UIWindow* w = keyWin();
    if (!w) return;
    UIViewController* vc = [UIViewController new];
    vc.view.backgroundColor = [UIColor blackColor];
    vc.modalPresentationStyle = UIModalPresentationFullScreen;

    g_stageLbl = [UILabel new]; g_stageLbl.textColor = UIColor.whiteColor;
    g_stageLbl.font = [UIFont boldSystemFontOfSize:16]; g_stageLbl.numberOfLines = 2;
    g_bar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    g_bar.progressTintColor = [UIColor colorWithRed:0.3 green:1 blue:0.4 alpha:1];
    g_bar.trackTintColor = [UIColor colorWithWhite:0.25 alpha:1];
    g_infoLbl = [UILabel new]; g_infoLbl.textColor = [UIColor lightGrayColor];
    g_infoLbl.font = [UIFont monospacedDigitSystemFontOfSize:12 weight:UIFontWeightRegular];
    g_infoLbl.numberOfLines = 2;

    __weak UIViewController* wvc = vc;
    UIButton* copyBtn = mkBtn(@"คัดลอกทั้งหมด", ^{
        NSString* all = logSnapshot();
        UIPasteboard.generalPasteboard.string = all;
        g_toast = [NSString stringWithFormat:@"คัดลอกแล้ว %lu ตัวอักษร ✓", (unsigned long)all.length];
        g_toastUntil = CFAbsoluteTimeGetCurrent() + 3;
        refreshUI();
    });
    UIButton* shareBtn = mkBtn(@"แชร์ไฟล์", ^{
        if (!g_path) return;
        UIActivityViewController* av = [[UIActivityViewController alloc]
            initWithActivityItems:@[[NSURL fileURLWithPath:g_path]] applicationActivities:nil];
        av.popoverPresentationController.sourceView = wvc.view;
        [wvc presentViewController:av animated:YES completion:nil];
    });
    UIButton* closeBtn = mkBtn(@"ปิด", ^{
        [g_timer invalidate]; g_timer = nil;
        [wvc dismissViewControllerAnimated:YES completion:nil];
    });
    UIStackView* row = [[UIStackView alloc] initWithArrangedSubviews:@[copyBtn, shareBtn, closeBtn]];
    row.axis = UILayoutConstraintAxisHorizontal; row.spacing = 8; row.distribution = UIStackViewDistributionFillEqually;
    [row.heightAnchor constraintEqualToConstant:40].active = YES;

    g_tv = [UITextView new];
    g_tv.backgroundColor = UIColor.blackColor;
    g_tv.textColor = [UIColor colorWithRed:0.3 green:1 blue:0.4 alpha:1];
    g_tv.font = [UIFont fontWithName:@"Menlo" size:9];
    g_tv.editable = NO; g_tv.selectable = YES;   // 长按可选择复制
    [g_tv setContentHuggingPriority:UILayoutPriorityDefaultLow forAxis:UILayoutConstraintAxisVertical];

    UIStackView* st = [[UIStackView alloc] initWithArrangedSubviews:@[g_stageLbl, g_bar, g_infoLbl, row, g_tv]];
    st.axis = UILayoutConstraintAxisVertical; st.spacing = 8;
    st.translatesAutoresizingMaskIntoConstraints = NO;
    [vc.view addSubview:st];
    UILayoutGuide* g = vc.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [st.topAnchor constraintEqualToAnchor:g.topAnchor constant:8],
        [st.bottomAnchor constraintEqualToAnchor:g.bottomAnchor constant:-8],
        [st.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:12],
        [st.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-12]]];

    [w.rootViewController presentViewController:vc animated:YES completion:nil];
    g_timer = [NSTimer scheduledTimerWithTimeInterval:0.4 repeats:YES block:^(NSTimer* t) { refreshUI(); }];
    refreshUI();
}

__attribute__((constructor))
static void entry(void) {
    @autoreleasepool {
        g_out = [NSMutableString new];
        NSString* doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,
                                                            NSUserDomainMask, YES).firstObject;
        g_path = [doc stringByAppendingPathComponent:@"ue_dump.txt"];
        g_fp = fopen(g_path.UTF8String, "w");
        L(@"loaded -> %@", g_path);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(35 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            g_runT0 = CFAbsoluteTimeGetCurrent();
            showLivePanel();
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                runDump();
                if (g_fp) { fclose(g_fp); g_fp = NULL; }
                dispatch_async(dispatch_get_main_queue(), ^{
                    g_done = true;
                    [g_timer invalidate]; g_timer = nil;
                    g_lastLen = 0; refreshUI();
                });
            });
        });
    }
}
