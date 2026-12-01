// dumper.mm v4 (= v3 + dumpReaderCode: 导出读取 Objects 的机器码以离线还原解密)
// dumper.mm v3
// 相对 v2 的关键修正:
//  1) findCfg 的 calls 上限把搜索截断在 __DATA 段首 ~507 字节(覆盖率 0.015%), 现改为“高位约束先剪枝 + 全段扫描”
//  2) 只扫 __DATA, 漏掉 __DATA_CONST / __DATA_DIRTY / __TEXT,__const —— 现代 UE 把 key 常量放只读段
//  3) 算法空间只有 XOR / rotl-XOR, 补 ADD / SUB / 全 64 位 rotl / rotr / 取反 / XOR slide
//  4) scoreCfg 逐项 vm_read 太慢, 改成 chunk 一次批量读 + 两阶段 early-exit(才敢全段穷举)
//  5) 解密失败时新增兜底: 堆内 vtable 聚类扫描 + 加密 chunk 形态定位, 直接产出类表
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach/mach.h>
#include <string>
#include <vector>
#include <unordered_map>
#include <unordered_set>
#include <algorithm>
#include <functional>
#include <string.h>
#include <stdio.h>

static uintptr_t g_base = 0, g_imgLo = 0, g_imgHi = 0;
static intptr_t  g_slide = 0;
static FILE*     g_fp = NULL;
static NSMutableString* g_out = nil;

static void setStatus(NSString* s);

static void emit(NSString* s, bool screen) {
    if (g_fp) { fprintf(g_fp, "%s\n", s.UTF8String); fflush(g_fp); }
    if (screen && g_out) { [g_out appendString:s]; [g_out appendString:@"\n"]; }
}
#define L(...)  emit([NSString stringWithFormat:__VA_ARGS__], true)
#define LF(...) emit([NSString stringWithFormat:__VA_ARGS__], false)

// ---------------- 基础读取 ----------------
static inline bool sr(uintptr_t a, void* d, size_t n) {
    if (!a || a < 0x100000000ULL) return false;
    if ((a >> 48) != 0 && (a >> 48) != 0xFFFF) return false;
    vm_size_t got = 0;
    return vm_read_overwrite(mach_task_self(), (vm_address_t)a, (vm_size_t)n,
                             (vm_address_t)d, &got) == KERN_SUCCESS && got == (vm_size_t)n;
}
template <class T> static inline bool rd(uintptr_t a, T& v) { return sr(a, &v, sizeof(T)); }

// 堆指针: 允许 0x0000_xxxx 与 0xffff_xxxx 两种 iOS 用户态布局
static inline bool isHeap(uintptr_t v) {
    if (v < 0x100000000ULL || (v & 7)) return false;
    uintptr_t hi = v >> 48;
    return hi == 0 || hi == 0xFFFF;
}
static inline bool inImg(uintptr_t v) { return v >= g_imgLo && v < g_imgHi; }

// ---------------- 段收集 ----------------
struct Seg { uintptr_t a; size_t sz; char nm[20]; };
static std::vector<Seg> g_segs;

static size_t readSeg(const Seg& s, std::vector<uint8_t>& buf) {
    buf.assign(s.sz, 0);
    size_t bad = 0;
    for (size_t off = 0; off < s.sz; ) {
        size_t chunk = std::min<size_t>(1u << 20, s.sz - off);
        vm_size_t got = 0;
        if (vm_read_overwrite(mach_task_self(), (vm_address_t)(s.a + off), (vm_size_t)chunk,
                              (vm_address_t)(buf.data() + off), &got) != KERN_SUCCESS) {
            for (size_t p = 0; p < chunk; p += 0x4000) {
                size_t m = std::min<size_t>(0x4000, chunk - p);
                vm_size_t g2 = 0;
                if (vm_read_overwrite(mach_task_self(), (vm_address_t)(s.a + off + p), (vm_size_t)m,
                                      (vm_address_t)(buf.data() + off + p), &g2) != KERN_SUCCESS) {
                    memset(buf.data() + off + p, 0, m);
                    bad++;
                }
            }
        }
        off += chunk;
    }
    return bad;
}

static void collectSegs(const struct mach_header_64* mh, intptr_t slide) {
    g_segs.clear();
    g_imgLo = UINTPTR_MAX; g_imgHi = 0;
    const uint8_t* p = (const uint8_t*)(mh + 1);
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command* lc = (const struct load_command*)p;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64* sg = (const struct segment_command_64*)lc;
            if (strcmp(sg->segname, "__PAGEZERO") != 0 && sg->vmsize) {
                g_imgLo = std::min<uintptr_t>(g_imgLo, (uintptr_t)(sg->vmaddr + slide));
                g_imgHi = std::max<uintptr_t>(g_imgHi, (uintptr_t)(sg->vmaddr + slide + sg->vmsize));
            }
            uintptr_t sa = (uintptr_t)(sg->vmaddr + slide);
            if (strncmp(sg->segname, "__DATA", 6) == 0 && sg->vmsize) {
                Seg s; s.a = sa; s.sz = (size_t)sg->vmsize;
                snprintf(s.nm, sizeof s.nm, "%.16s", sg->segname);
                g_segs.push_back(s);
            } else if (strcmp(sg->segname, "__TEXT") == 0 && sg->nsects) {
                const struct section_64* sc = (const struct section_64*)((const uint8_t*)sg + sizeof(*sg));
                for (uint32_t j = 0; j < sg->nsects; j++, sc++) {
                    if (!strcmp(sc->sectname, "__const") || !strcmp(sc->sectname, "__cstring")) {
                        if (!sc->size) continue;
                        Seg s; s.a = (uintptr_t)(sc->addr + slide); s.sz = (size_t)sc->size;
                        snprintf(s.nm, sizeof s.nm, "TEXT,%.13s", sc->sectname);
                        g_segs.push_back(s);
                    }
                }
            }
        }
        p += lc->cmdsize;
    }
}

// ---------------- 解密算法族 ----------------
enum { A_PLAIN = 0, A_XOR, A_ADD, A_SUB, A_ROTL, A_ROTR, A_NOT };
static const char* algoName(int a) {
    switch (a) {
        case A_PLAIN: return "plain";
        case A_XOR:   return "xor";
        case A_ADD:   return "add(enc-key)";
        case A_SUB:   return "sub(key-enc)";
        case A_ROTL:  return "rotl(enc)^key";
        case A_ROTR:  return "rotr(enc)^key";
        case A_NOT:   return "~enc^key";
    }
    return "?";
}
static inline uint64_t rot64l(uint64_t x, int n) { n &= 63; return n ? ((x << n) | (x >> (64 - n))) : x; }
static inline uint64_t rot64r(uint64_t x, int n) { n &= 63; return n ? ((x >> n) | (x << (64 - n))) : x; }

struct Cfg {
    uint64_t key = 0;
    int algo = A_XOR;
    int shift = 0;
    int objMode = 0;      // 0=对象指针同一算法 1=对象指针仅 XOR key 2=对象指针 XOR okey 3=对象指针不加密
    uint64_t okey = 0;
    uint64_t stride = 0x18;
    int probe = 64;
    int score = -1;
};

static inline uintptr_t decode(uintptr_t e, const Cfg& c) {
    uint64_t k = c.key, r = (uint64_t)e;
    switch (c.algo) {
        case A_PLAIN: r = (uint64_t)e;            break;
        case A_XOR:   r = (uint64_t)e ^ k;        break;
        case A_ADD:   r = (uint64_t)e - k;        break;
        case A_SUB:   r = k - (uint64_t)e;        break;
        case A_ROTL:  r = rot64l((uint64_t)e, c.shift) ^ k; break;
        case A_ROTR:  r = rot64r((uint64_t)e, c.shift) ^ k; break;
        case A_NOT:   r = (~(uint64_t)e) ^ k;     break;
    }
    return (uintptr_t)r;
}
static inline uintptr_t decObj(uint64_t e, const Cfg& c) {
    switch (c.objMode) {
        case 0: return decode((uintptr_t)e, c);
        case 1: return (uintptr_t)(e ^ c.key);
        case 2: return (uintptr_t)(e ^ c.okey);
        case 3: return (uintptr_t)e;
    }
    return (uintptr_t)e;
}

// ---------------- 打分 ----------------
// 分两阶段: 先 12 项(便宜), 通过再看 64 项, 否则全段穷举会慢到不可用
static int scoreOnce(uintptr_t objs, const Cfg& c, int cnt) {
    uint64_t enc0 = 0;
    if (!rd(objs, enc0) || !enc0) return -1;
    uintptr_t chunk = decode(enc0, c);
    if (!isHeap(chunk)) return -1;
    std::vector<uint8_t> cb((size_t)cnt * c.stride);
    if (!sr(chunk, cb.data(), cb.size())) return -1;
    int good = 0, seen = 0;
    for (int i = 0; i < cnt; i++) {
        uint64_t e = *(const uint64_t*)(cb.data() + (size_t)i * c.stride);
        if (!e) continue;
        seen++;
        uintptr_t o = decObj(e, c);
        if (!isHeap(o)) continue;
        uint8_t b[0x28];
        if (!sr(o, b, sizeof b)) continue;
        uintptr_t vt = *(const uintptr_t*)b;
        if (!inImg(vt)) continue;
        good++;
        uintptr_t cls = *(const uintptr_t*)(b + 0x10);
        if (isHeap(cls)) good++;
    }
    if (seen < 4) return -1;                 // chunk 前几项允许有空槽, 但至少 4 个可用
    if (cnt < c.probe) {
        // 早期阶段: 平均分 < 1.25 直接放弃
        if (good * 4 < seen * 5) return -1;
        return 0;   // 通过早期, 交给完整阶段
    }
    if (seen < 8) return -1;                 // 完整阶段要求更多有效项, 压掉巧合
    return (good * 4 >= seen * 5) ? good : -1;
}

static int scoreCfg(uintptr_t objs, const Cfg& c) {
    int s = scoreOnce(objs, c, 12);
    if (s < 0) return -1;
    return scoreOnce(objs, c, c.probe);
}

static bool tryCfg(uintptr_t objs, uint64_t K, int algo, int shift, Cfg& best, long& nv) {
    static const uint64_t strides[2] = {0x18, 0x10};
    for (int om = 0; om < 4; om++) {
        for (int si = 0; si < 2; si++) {
            Cfg c;
            c.key = K; c.algo = algo; c.shift = shift;
            c.objMode = om; c.okey = K; c.stride = strides[si]; c.probe = 64;
            nv++;
            int sc = scoreCfg(objs, c);
            if (sc > best.score) { c.score = sc; best = c; }
        }
    }
    return best.score >= 0;
}

// ---------------- key 搜索 ----------------
// 关键剪枝: 解出的 chunk 指针高 16 位必须为 0 (或 0xFFFF), 而 key 是段内常量,
// 于是 K 的高 16 位被 enc0 的目标高位唯一约束 —— 只需检查高位匹配的那个 qword,
// 全段扫描从“不可能完成”变成毫秒级。
static bool findCfg(uintptr_t objs, uintptr_t hintKeys, Cfg& best) {
    uint64_t enc0 = 0;
    if (!rd(objs, enc0) || !enc0) return false;
    best = Cfg(); best.score = -1;
    long nv = 0;
    uint16_t hi = (uint16_t)(enc0 >> 48);

    tryCfg(objs, 0, A_PLAIN, 0, best, nv);
    if (best.score >= 0) { L(@"  cfg: 未加密 (plain)"); return true; }

    std::unordered_set<uint16_t> want;
    std::unordered_map<uint16_t, std::vector<int>> rotL, rotR;
    want.insert(hi); want.insert((uint16_t)(hi - 1)); want.insert((uint16_t)(hi + 1));
    for (int n = 1; n < 64; n++) {
        uint16_t a = (uint16_t)(rot64l(enc0, n) >> 48);
        uint16_t b = (uint16_t)(rot64r(enc0, n) >> 48);
        rotL[a].push_back(n); rotR[b].push_back(n);
        want.insert(a); want.insert(b);
    }
    // 0xFFFF 布局的另一半
    uint64_t enc0f = enc0 ^ 0xFFFF000000000000ULL;
    want.insert((uint16_t)(enc0f >> 48));

    auto feed = [&](uint64_t v) {
        if (!v) return;
        uint16_t h = (uint16_t)(v >> 48);
        auto it = rotL.find(h);
        if (it != rotL.end()) for (int n : it->second) tryCfg(objs, v, A_ROTL, n, best, nv);
        auto it2 = rotR.find(h);
        if (it2 != rotR.end()) for (int n : it2->second) tryCfg(objs, v, A_ROTR, n, best, nv);
        if (h == hi || h == (uint16_t)(hi - 1) || h == (uint16_t)(hi + 1)) {
            tryCfg(objs, v, A_XOR, 0, best, nv);
            tryCfg(objs, v, A_ADD, 0, best, nv);
            tryCfg(objs, v, A_SUB, 0, best, nv);
            tryCfg(objs, ~v, A_XOR, 0, best, nv);
        }
    };

    CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
    long hits = 0;
    std::vector<uint64_t> reported;
    for (size_t si = 0; si < g_segs.size(); si++) {
        const Seg& s = g_segs[si];
        if (s.sz > ((size_t)64 << 20)) {                 // 超大只读段跳过, 免得一次性吃掉几十 MB
            L(@"  skip seg %s (%.0f MB)", s.nm, (double)s.sz / 1048576.0);
            continue;
        }
        setStatus([NSString stringWithFormat:@"🔑 搜 key %zu/%zu  %s", si + 1, g_segs.size(), s.nm]);
        std::vector<uint8_t> b;
        readSeg(s, b);
        size_t n = b.size() / 8;
        const uint64_t* q = (const uint64_t*)(b.size() >= 8 ? b.data() : nullptr);
        if (!q || n < 4) continue;
        for (size_t i = 0; i < n; i++) {
            uint64_t v = q[i];
            if (!v) continue;
            uint16_t h = (uint16_t)(v >> 48);
            bool maybe = want.count(h) || want.count((uint16_t)(h ^ 0xFFFF));
            if (maybe) {
                hits++;
                if (reported.size() < 24) reported.push_back(v);
                feed(v);
                feed(v ^ (uint64_t)g_slide);
            }
            // 相邻 2 / 4 qword 的 XOR 组合(key 由多个常量拼出来时)
            if (i + 1 < n) {
                uint64_t w = v ^ q[i + 1];
                if (want.count((uint16_t)(w >> 48))) { hits++; feed(w); }
            }
            if (i + 3 < n) {
                uint64_t w = v ^ q[i + 1] ^ q[i + 2] ^ q[i + 3];
                if (want.count((uint16_t)(w >> 48))) { hits++; feed(w); }
            }
            if (best.score >= 0 && hits > 64) goto done;
        }
    }
done:
    if (hintKeys) {
        uint64_t kk[4] = {0,0,0,0};
        if ((int)rd(hintKeys, kk[0]) | (int)rd(hintKeys + 8, kk[1]) | (int)rd(hintKeys + 16, kk[2]) | (int)rd(hintKeys + 24, kk[3])) {
            for (int i = 0; i < 4; i++) { feed(kk[i]); feed(kk[i] ^ kk[(i + 1) & 3]); }
        }
    }
    L(@"  key search: hits=%ld  verify=%ld  %.1fs", hits, nv,
      CFAbsoluteTimeGetCurrent() - t0);
    if (best.score < 0 && !reported.empty()) {
        L(@"  候选 key(段内高位匹配), 供人工核对:");
        for (size_t i = 0; i < reported.size(); i++)
            L(@"    #%zu 0x%016llx", i, (unsigned long long)reported[i]);
    }
    return best.score >= 0;
}

// ---------------- GUObjectArray 候选 ----------------
struct Cand { uintptr_t addr, objs; uint32_t mx, nm, mc, nc; };

static std::vector<Cand> findCands(const std::vector<uint8_t>& buf, uintptr_t dStart) {
    std::vector<Cand> v;
    size_t sz = buf.size();
    for (size_t off = 0; off + 0x38 <= sz; off += 8) {
        uintptr_t objs = *(const uintptr_t*)(buf.data() + off + 0x10);
        if (!isHeap(objs)) continue;
        uint32_t mx = *(const uint32_t*)(buf.data() + off + 0x20);
        uint32_t nm = *(const uint32_t*)(buf.data() + off + 0x24);
        uint32_t mc = *(const uint32_t*)(buf.data() + off + 0x28);
        uint32_t nc = *(const uint32_t*)(buf.data() + off + 0x2C);
        if (nm < 5000 || nm > 8000000) continue;
        if (mx < nm || mx > 8000000) continue;
        if (mx % 0x10000) continue;
        if (mc < mx / 0x10000 || mc > mx / 0x10000 + 1) continue;
        uint32_t need = (nm + 0xFFFF) / 0x10000;
        if (nc < need || nc > need + 1) continue;
        v.push_back({dStart + off, objs, mx, nm, mc, nc});
    }
    return v;
}

// ---------------- 堆兜底扫描 ----------------
static std::unordered_map<uintptr_t,int> g_vtcache;   // vt -> 1/0
static bool vtableOK(uintptr_t vt) {
    auto it = g_vtcache.find(vt);
    if (it != g_vtcache.end()) return it->second != 0;
    uint64_t f0 = 0, f1 = 0;
    bool ok = rd(vt, f0) && inImg((uintptr_t)f0) && rd(vt + 8, f1) && inImg((uintptr_t)f1);
    g_vtcache[vt] = ok ? 1 : 0;
    return ok;
}

// 加密 chunk 的形态特征: 步长 0x18 处连续大量非零 qword 且高 16 位恒定
// (对象指针高 16 位为 0, 异或常量后高位就恒等于 key 高位)
static void scanEncChunkShape(const uint64_t* w, size_t nq, uintptr_t base, std::vector<uintptr_t>& out) {
    if (nq < 3 * 300) return;
    for (size_t i = 0; i + 3 * 300 <= nq; i++) {
        uint64_t v = w[i];
        if (!v) continue;
        uint16_t h = (uint16_t)(v >> 48);
        if (!h || h == 0xFFFF) continue;
        size_t a = i; int run = 0;
        while (a + 3 <= nq && w[a] && (uint16_t)(w[a] >> 48) == h) { run++; a += 3; }
        if (run >= 300) {
            out.push_back(base + i * 8);
            i = a;
        }
    }
}

// ---------------- 已知明文求解: 数据结构 ----------------
static std::vector<uintptr_t> g_known;
static std::vector<uint32_t>  g_knownIdx;                      // 对应 UObject+0xC (InternalIndex)                         // 堆里所有"带 vtable 的对象"地址(明文)
static std::vector<std::pair<int,uintptr_t>> g_itemArrs;       // (通过项数, 疑似 FUObjectItem 数组起点)

// FUObjectItem(0x18): +0 Object*(加密)  +8 Flags(4) ClusterRootIndex(4, 通常 0/-1)  +0x10 SerialNumber(4)
static inline bool itemOK(const uint64_t* w, size_t i, size_t nq) {
    if (i + 3 > nq) return false;
    if (!w[i]) return false;
    uint32_t cr = (uint32_t)(w[i + 1] >> 32);
    if (cr != 0 && cr != 0xFFFFFFFFu) return false;
    if ((uint32_t)w[i + 2] >= 0x10000000u) return false;
    return true;
}
static void scanItemArrays(const uint64_t* w, size_t nq, uintptr_t base,
                           std::vector<std::pair<int,uintptr_t>>& out) {
    for (size_t i = 0; i + 3 * 64 <= nq; i++) {
        if (!itemOK(w, i, nq)) continue;
        bool all8 = true;
        for (int k = 1; k < 8; k++) if (!itemOK(w, i + 3 * k, nq)) { all8 = false; break; }
        if (!all8) continue;
        size_t a = i; int pass = 0, gap = 0;
        while (a + 3 <= nq && gap <= 4) {
            if (itemOK(w, a, nq)) { pass++; gap = 0; } else gap++;
            a += 3;
        }
        if (pass >= 300) {
            if (out.size() < 4096) out.push_back({pass, base + i * 8});
            i = a;
        }
    }
}

static void heapFallback(uintptr_t objsHint) {
    setStatus(@"🧠 解密失败, 转入堆扫描兜底…");
    L(@"---- HEAP FALLBACK: vtable 聚类 (不需要 key) ----");

    std::unordered_map<uintptr_t,int> hist;
    std::unordered_map<uintptr_t,uintptr_t> samp;
    std::unordered_map<uintptr_t,uintptr_t> sampVt;
    std::vector<uintptr_t> encChunks;
    long long scannedMB = 0, objsFound = 0;
    CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();

    vm_address_t addr = 0x100000000ULL;
    const vm_address_t limit = 0x0000FF0000000000ULL;
    std::vector<uint8_t> buf;

    while (addr < limit) {
        vm_size_t rsz = 0;
        vm_region_basic_info_data_64_t bi;
        mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t op = MACH_PORT_NULL;
        vm_address_t q = addr;
        kern_return_t kr = vm_region_64(mach_task_self(), &q, &rsz, VM_REGION_BASIC_INFO_64,
                                         (vm_region_info_t)&bi, &cnt, &op);
        if (op != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), op);
        if (kr != KERN_SUCCESS) break;
        if (q + rsz <= addr) { addr += 0x4000; continue; }
        addr = q + rsz;

        if (!(bi.protection & VM_PROT_READ)) continue;
        if (bi.protection & VM_PROT_EXECUTE) continue;
        if (rsz < 0x4000) continue;
        if (rsz > (vm_size_t)512 << 20) continue;          // 跳过纹理/音频大块
        if (scannedMB > 2048) break;

        for (vm_size_t off = 0; off < rsz; off += (vm_size_t)1 << 20) {
            size_t m = (size_t)std::min<vm_size_t>((vm_size_t)1 << 20, rsz - off);
            if (m < 0x40) break;
            buf.resize(m);
            if (!sr((uintptr_t)(q + off), buf.data(), m)) continue;
            scannedMB += (long long)(m >> 20);
            const uint64_t* w = (const uint64_t*)buf.data();
            size_t nq = m / 8;

            for (size_t i = 0; i + 5 <= nq; i++) {
                uint64_t vt = w[i];
                if (!inImg((uintptr_t)vt) || (vt & 7)) continue;
                uint64_t cls = w[i + 2];
                if (cls && !isHeap((uintptr_t)cls)) continue;
                uint64_t out = w[i + 4];
                if (out && !isHeap((uintptr_t)out)) continue;
                uintptr_t o = (uintptr_t)(q + off + i * 8);
                if (!vtableOK((uintptr_t)vt)) continue;
                hist[(uintptr_t)vt]++;
                if (!samp.count((uintptr_t)vt)) { samp[(uintptr_t)vt] = o; sampVt[(uintptr_t)vt] = (uintptr_t)vt; }
                objsFound++;
                g_known.push_back(o);
                g_knownIdx.push_back((uint32_t)(w[i + 1] >> 32));
            }
            scanEncChunkShape(w, nq, (uintptr_t)(q + off), encChunks);
            scanItemArrays(w, nq, (uintptr_t)(q + off), g_itemArrs);

            if ((scannedMB % 256) == 0)
                setStatus([NSString stringWithFormat:@"🧠 堆扫描 %.0f MB  对象 %lld  类 %zu  %.0fs",
                           (double)scannedMB, objsFound, hist.size(),
                           CFAbsoluteTimeGetCurrent() - t0]);
        }
    }

    L(@"heap scanned ~%lld MB, obj-like=%lld, vtable types=%zu, %.1fs",
      scannedMB, objsFound, hist.size(), CFAbsoluteTimeGetCurrent() - t0);

    if (!encChunks.empty()) {
        LF(@"---- 疑似加密 chunk (高 16 位恒定 + 0x18 步长) ----");
        for (size_t i = 0; i < encChunks.size() && i < 16; i++) {
            LF(@"  chunk?  %p", (void*)encChunks[i]);
            uint64_t e0 = 0;
            if (rd(encChunks[i], e0))
                LF(@"          enc0 = 0x%016llx   high16 = 0x%04x", (unsigned long long)e0,
                  (unsigned)(e0 >> 48));
        }
        LF(@"  用法: 把上面的 enc0 当 (enc chunk0) 代入, 其 high16 就是 key 的高 16 位;");
        LF(@"        再把对应 chunk 的地址与 objsHint=%p 对照, 即可确认是不是 GUObjectArray 的 chunk 数组。",
          (void*)objsHint);
    }

    if (hist.empty()) { L(@"!! 堆里也没有 vtable 特征 —— 对象与 vtable 都被加密/混淆, 需静态定位解密函数"); return; }

    std::vector<std::pair<uintptr_t,int>> v(hist.begin(), hist.end());
    std::sort(v.begin(), v.end(), [](const std::pair<uintptr_t,int>& a, const std::pair<uintptr_t,int>& b) {
        return a.second > b.second;
    });
    L(@"---- CLASS HISTOGRAM (vtable 明文的聚类; vt 为 RVA, 跨次运行稳定) ----");
    int shown = 0;
    for (size_t i = 0; i < v.size() && shown < 200; i++) {
        if (v[i].second < 30) continue;
        uintptr_t vt = v[i].first;
        uintptr_t o = samp[vt];
        uint8_t b[0x28] = {0};
        sr(o, b, sizeof b);
        uint32_t ni = *(uint32_t*)(b + 0x18);
        L(@"  [%3d] vt=+0x%-10lx count=%-7d sample=%p ni=0x%x",
          shown + 1, (unsigned long)(vt - g_base), v[i].second, (void*)o, ni);
        shown++;
    }
    L(@"classes(total)=%zu  printed=%d", v.size(), shown);
}

// ---------------- 已知明文求解 ----------------
// 原理: 堆扫描得到大量真实对象地址 X 及其 InternalIndex(+0xC)。真实 FUObjectItem 数组第 k 项解密后必须是
// 一个 InternalIndex == base+k 的对象。对第 0 个密文 e0 枚举 X 反推 K, 再要求 >=90% 项同时满足
// "解密结果∈已知对象集" 和 "index-位置 恒等于同一个 base", 单靠地址落在集合里不够 (集合很密, 会大量误报)。
static bool keyFrom(int algo, int sh, uint64_t e, uint64_t X, uint64_t& K) {
    switch (algo) {
        case A_PLAIN: K = 0; return true;
        case A_XOR:  K = e ^ X; return true;
        case A_ADD:  K = e - X; return true;          // decode = e - K
        case A_SUB:  K = X + e; return true;          // decode = K - e
        case A_NOT:  K = (~e) ^ X; return true;       // decode = ~e ^ K
        case A_ROTL: K = rot64l(e, sh) ^ X; return true;
        case A_ROTR: K = rot64r(e, sh) ^ X; return true;
    }
    return false;
}

// 导出离线分析数据: 已知对象(addr idx) + 每个候选数组的原始 item
static void exportForOffline(const Cand& bc) {
    NSString* doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString* pk = [doc stringByAppendingPathComponent:@"ue_known.txt"];
    NSString* pi = [doc stringByAppendingPathComponent:@"ue_items.txt"];
    if (FILE* f = fopen(pk.UTF8String, "w")) {
        fprintf(f, "# base=%p slide=%p objs=%p\n", (void*)g_base, (void*)g_slide, (void*)bc.objs);
        for (size_t i = 0; i < g_known.size(); i++)
            fprintf(f, "%lx %x\n", (unsigned long)g_known[i], g_knownIdx[i]);
        fclose(f);
    }
    if (FILE* f = fopen(pi.UTF8String, "w")) {
        std::vector<std::pair<int,uintptr_t>> arr = g_itemArrs;
        std::sort(arr.begin(), arr.end(),
                  [](const std::pair<int,uintptr_t>& a, const std::pair<int,uintptr_t>& b) { return a.first > b.first; });
        for (size_t ai = 0; ai < arr.size() && ai < 24; ai++) {
            uint8_t raw[128 * 0x18];
            if (!sr(arr[ai].second, raw, sizeof raw)) continue;
            fprintf(f, "ARR %lx pass=%d\n", (unsigned long)arr[ai].second, arr[ai].first);
            for (int k = 0; k < 128; k++) {
                const uint64_t* q = (const uint64_t*)(raw + (size_t)k * 0x18);
                fprintf(f, "%d %llx %llx %llx\n", k, (unsigned long long)q[0], (unsigned long long)q[1], (unsigned long long)q[2]);
            }
        }
        fclose(f);
    }
    L(@"已导出离线数据: ue_known.txt (%zu 对象), ue_items.txt", g_known.size());
}

static bool solveKnown(const Cand& bc, Cfg& out) {
    setStatus(@"🔎 已知明文求解 key…");
    L(@"---- KNOWN-PLAINTEXT SOLVER ----");
    L(@"known objs=%zu  item-array candidates=%zu", g_known.size(), g_itemArrs.size());
    if (g_known.size() < 1000 || g_itemArrs.empty()) { L(@"数据不足, 放弃"); return false; }
    exportForOffline(bc);
    std::sort(g_itemArrs.begin(), g_itemArrs.end(),
              [](const std::pair<int,uintptr_t>& a, const std::pair<int,uintptr_t>& b) { return a.first > b.first; });
    if (g_itemArrs.size() > 24) g_itemArrs.resize(24);
    std::unordered_map<uintptr_t, uint32_t> S;
    S.reserve(g_known.size() * 2);
    for (size_t i = 0; i < g_known.size(); i++) S[g_known[i]] = g_knownIdx[i];
    CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
    int totalHits = 0;

    struct AS { int a, s; };
    std::vector<AS> plain = {{A_PLAIN,0},{A_XOR,0},{A_ADD,0},{A_SUB,0},{A_NOT,0}};
    std::vector<AS> rots;
    for (int n = 1; n < 64; n++) { rots.push_back({A_ROTL, n}); rots.push_back({A_ROTR, n}); }

    for (int pass = 0; pass < 2; pass++) {
        const std::vector<AS>& algos = pass == 0 ? plain : rots;
        for (size_t ai = 0; ai < g_itemArrs.size(); ai++) {
            uintptr_t P = g_itemArrs[ai].second;
            uint8_t raw[48 * 0x18];
            if (!sr(P, raw, sizeof raw)) continue;
            std::vector<uint64_t> E; std::vector<int> pos;
            for (int k = 0; k < 48; k++) {
                uint64_t e = *(const uint64_t*)(raw + (size_t)k * 0x18);
                if (e) { E.push_back(e); pos.push_back(k); }
            }
            if (E.size() < 12) continue;
            { std::unordered_set<uint64_t> d(E.begin(), E.end());       // 密文本身必须各不相同
              if (d.size() * 10 < E.size() * 9) continue; }

            for (const AS& al : algos) {
                for (size_t xi = 0; xi < g_known.size(); xi++) {
                    uint64_t K;
                    if (!keyFrom(al.a, al.s, E[0], (uint64_t)g_known[xi], K)) break;
                    Cfg c; c.key = K; c.algo = al.a; c.shift = al.s; c.okey = K; c.objMode = 0;
                    int64_t base = (int64_t)g_knownIdx[xi] - pos[0];
                    auto i1 = S.find(decode((uintptr_t)E[1], c));
                    if (i1 == S.end() || (int64_t)i1->second - pos[1] != base) {
                        if (al.a == A_PLAIN) break; else continue;
                    }
                    size_t good = 0;
                    std::unordered_set<uintptr_t> dec;
                    for (size_t k = 0; k < E.size(); k++) {
                        uintptr_t o = decode((uintptr_t)E[k], c);
                        auto it = S.find(o);
                        if (it != S.end() && (int64_t)it->second - pos[k] == base) { good++; dec.insert(o); }
                    }
                    if (good * 10 < E.size() * 9 || dec.size() * 10 < E.size() * 9) {
                        if (al.a == A_PLAIN) break; else continue;
                    }

                    L(@"  命中: algo=%s shift=%d key=0x%016llx  (%zu/%zu 项 index 连续)  arr=%p  firstIdx=%lld",
                      algoName(al.a), al.s, (unsigned long long)K, good, E.size(), (void*)P, (long long)base);
                    if (++totalHits > 12) { L(@"命中过多, 停止"); return false; }

                    uintptr_t A = 0; uint32_t ci = 0;
                    if (base >= 0) {
                        ci = (uint32_t)(base / 0x10000);
                        A = P - (uintptr_t)(base % 0x10000) * 0x18;
                        L(@"  数组起点(index 0 of chunk %u) = %p", ci, (void*)A);
                    }

                    Cfg d2 = c; d2.stride = 0x18; d2.probe = 64;
                    int sc = scoreCfg(bc.objs, d2);                // 假设 chunk 指针与 item 指针同算法同 key
                    if (sc >= 0) {
                        d2.score = sc; out = d2;
                        L(@"  解出: chunk 指针与 object 指针共用 key=0x%016llx algo=%s", (unsigned long long)K, algoName(al.a));
                        return true;
                    }
                    uint64_t encc = 0, Kc = 0;
                    if (A && rd(bc.objs + (uintptr_t)ci * 8, encc)) {
                        if (al.a == A_PLAIN) {
                            keyFrom(A_XOR, 0, encc, (uint64_t)A, Kc);
                            d2.algo = A_XOR; d2.key = Kc; d2.objMode = 3;
                            sc = scoreCfg(bc.objs, d2);
                            L(@"  object 指针明文; chunk XOR key=0x%016llx score=%d", (unsigned long long)Kc, sc);
                            if (sc >= 0) { d2.score = sc; out = d2; return true; }
                        } else if (al.a == A_XOR) {
                            keyFrom(A_XOR, 0, encc, (uint64_t)A, Kc);
                            d2.key = Kc; d2.okey = K; d2.objMode = 2;
                            sc = scoreCfg(bc.objs, d2);
                            L(@"  chunk key=0x%016llx  object key=0x%016llx  score=%d", (unsigned long long)Kc, (unsigned long long)K, sc);
                            if (sc >= 0) { d2.score = sc; out = d2; return true; }
                        } else {
                            keyFrom(al.a, al.s, encc, (uint64_t)A, Kc);
                            L(@"  非 XOR: chunk key=0x%016llx  object key=0x%016llx (暂无法自动组合, 请人工核对)",
                              (unsigned long long)Kc, (unsigned long long)K);
                        }
                    }
                }
                if (CFAbsoluteTimeGetCurrent() - t0 > 120) { L(@"求解超时"); return false; }
            }
        }
    }
    L(@"已知明文求解无结果 (%.1fs)", CFAbsoluteTimeGetCurrent() - t0);
    return false;
}

// ---------------- 枚举 ----------------
static void dumpObjects(const Cand& bc, const Cfg& cfg) {
    uint32_t num = bc.nm, nchunks = bc.nc;
    { uint32_t cur = 0; if (rd(bc.addr + 0x24, cur) && cur >= num && cur <= bc.mx) num = cur; }
    std::unordered_map<uintptr_t, int> hist;
    std::unordered_map<uintptr_t, uintptr_t> sample, sampleVt;
    std::vector<uint8_t> cbuf;
    int n = 0, rejected = 0, badChunks = 0;
    L(@"---- OBJECTS (前 200 个; 全部写入 ue_dump.txt) ----");
    for (uint32_t ci = 0; ci < nchunks; ci++) {
        setStatus([NSString stringWithFormat:@"📦 chunk %u/%u  已得 %d", ci + 1, nchunks, n]);
        uintptr_t enc = 0;
        if (!rd(bc.objs + (uintptr_t)ci * 8, enc) || !enc) continue;
        uintptr_t chunk = decode(enc, cfg);
        if (!isHeap(chunk)) { badChunks++; continue; }
        if (num <= ci * 0x10000) break;          // 防止读到 Num 之外的 chunk
        uint32_t cnt = std::min<uint32_t>(0x10000, num - ci * 0x10000);
        cbuf.assign((size_t)cnt * cfg.stride, 0);
        if (!sr(chunk, cbuf.data(), cbuf.size())) { badChunks++; LF(@"chunk %u 读取失败 %p", ci, (void*)chunk); continue; }
        for (uint32_t j = 0; j < cnt; j++) {
            uint64_t oEnc = *(const uint64_t*)(cbuf.data() + (size_t)j * cfg.stride);
            if (!oEnc) continue;
            uintptr_t o = decObj(oEnc, cfg);
            uint8_t b[0x28];
            if (!isHeap(o) || !sr(o, b, sizeof b)) { rejected++; continue; }
            uintptr_t vt  = *(const uintptr_t*)(b + 0x00);
            uintptr_t cls = *(const uintptr_t*)(b + 0x10);
            uint32_t  ni  = *(const uint32_t*)(b + 0x18);
            uintptr_t out = *(const uintptr_t*)(b + 0x20);
            if (!inImg(vt)) { rejected++; continue; }
            n++;
            hist[cls]++;
            if (!sample.count(cls)) { sample[cls] = o; sampleVt[cls] = vt; }
            uint32_t idx = ci * 0x10000 + j;
            NSString* line = [NSString stringWithFormat:
                @"[%06u] %p  vt=+0x%lx  cls=%p  ni=0x%x  outer=%p",
                idx, (void*)o, (unsigned long)(vt - g_base), (void*)cls, ni, (void*)out];
            emit(line, n <= 200);
        }
    }
    L(@"objects = %d, rejected = %d, badChunks = %d, classes = %zu", n, rejected, badChunks, (size_t)hist.size());
    std::vector<std::pair<uintptr_t,int>> v(hist.begin(), hist.end());
    std::sort(v.begin(), v.end(), [](const std::pair<uintptr_t,int>& a, const std::pair<uintptr_t,int>& b) {
        return a.second > b.second;
    });
    L(@"---- CLASS HISTOGRAM (vt = vtable 相对 base 的 RVA) ----");
    for (size_t i = 0; i < v.size() && i < 120; i++)
        L(@"  cls=%p  count=%d  sample=%p  vt=+0x%lx", (void*)v[i].first, v[i].second,
          (void*)sample[v[i].first], (unsigned long)(sampleVt[v[i].first] - g_base));
    L(@"=== DONE ===");
}


// ======================= v4: 定位"读取 GUObjectArray.Objects"的代码 =======================
// 目的: 解密算法/密钥在游戏自己的取对象代码里. 导出该处机器码 + 窗口内所有 ADRP 全局量的当前值,
//       离线即可读出解密过程 (写入 ue_dump.txt, 不需要任何猜测).
static bool adrpTarget(uint32_t w, uintptr_t pc, uintptr_t& page, uint32_t& rdg) {
    if ((w & 0x9F000000) != 0x90000000) return false;
    rdg = w & 31;
    int64_t imm = (int64_t)((((w >> 5) & 0x7FFFF) << 2) | ((w >> 29) & 3));
    if (imm & 0x100000) imm |= ~(int64_t)0x1FFFFF;
    page = (uintptr_t)((int64_t)(pc & ~(uintptr_t)0xFFF) + (imm << 12));
    return true;
}
// ADRP 之后 8 条内, 同寄存器的 ADD / LDR(x,w) 算出的完整地址
static bool followAddr(const uint32_t* ins, size_t i0, size_t n, uint32_t rdg, uintptr_t page,
                       uintptr_t& addr, int& kind) {
    for (size_t j = i0 + 1; j <= i0 + 8 && j < n; j++) {
        uint32_t w = ins[j];
        if (((w >> 5) & 31) != rdg) continue;
        if ((w & 0xFF800000) == 0x91000000) {                                   // ADD Xd, Xn, #imm
            uint32_t im = (w >> 10) & 0xFFF; if ((w >> 22) & 1) im <<= 12;
            addr = page + im; kind = 0; return true;
        }
        if ((w & 0xFFC00000) == 0xF9400000) { addr = page + (((w >> 10) & 0xFFF) << 3); kind = 1; return true; } // LDR Xt
        if ((w & 0xFFC00000) == 0xB9400000) { addr = page + (((w >> 10) & 0xFFF) << 2); kind = 2; return true; } // LDR Wt
    }
    return false;
}
static void dumpReaderCode(uintptr_t sBase) {
    setStatus(@"🔬 หาโค้ดที่อ่าน GUObjectArray");
    const struct mach_header_64* mh = (const struct mach_header_64*)_dyld_get_image_header(0);
    uintptr_t tl = 0, th = 0;
    const uint8_t* p = (const uint8_t*)(mh + 1);
    for (uint32_t i = 0; i < mh->ncmds; i++) {
        const struct load_command* lc = (const struct load_command*)p;
        if (lc->cmd == LC_SEGMENT_64) {
            const struct segment_command_64* sg = (const struct segment_command_64*)lc;
            if (strcmp(sg->segname, "__TEXT") == 0) { tl = (uintptr_t)(sg->vmaddr + g_slide); th = tl + (uintptr_t)sg->vmsize; }
        }
        p += lc->cmdsize;
    }
    if (!tl) { L(@"dumpReaderCode: no __TEXT"); return; }
    const uint32_t* ins = (const uint32_t*)tl;
    size_t n = (th - tl) / 4;
    uintptr_t page = sBase & ~(uintptr_t)0xFFF, lo = sBase, hi = sBase + 0x38;
    int shown = 0, total = 0; uintptr_t lastPc = 0;
    LF(@"==== XREF: code reading GUObjectArray @%p (static 0x%lx, RVA 0x%lx) ====",
       (void*)sBase, (unsigned long)(sBase - g_slide), (unsigned long)(sBase - g_base));
    for (size_t i = 8; i + 64 < n && shown < 10; i++) {
        if ((i & 0xFFFFF) == 0) setStatus([NSString stringWithFormat:@"🔬 สแกนโค้ด %d%%", (int)(i * 100 / n)]);
        uintptr_t pc = tl + i * 4, pg = 0, a = 0; uint32_t rdg = 0; int kind = 0;
        if (!adrpTarget(ins[i], pc, pg, rdg) || pg != page) continue;
        if (!followAddr(ins, i, n, rdg, pg, a, kind) || a < lo || a >= hi) continue;
        total++;
        if (lastPc && pc - lastPc < 0x200) continue;
        lastPc = pc; shown++;
        LF(@"-- xref#%d pc=%p (static 0x%lx, RVA 0x%lx)  struct+0x%lx  via %s",
           shown, (void*)pc, (unsigned long)(pc - g_slide), (unsigned long)(pc - g_base),
           (unsigned long)(a - sBase), kind == 0 ? "ADD" : "LDR");
        for (int r = -8; r < 56; r += 4)
            LF(@"   %p: %08x %08x %08x %08x", (void*)(pc + r * 4),
               ins[i + r], ins[i + r + 1], ins[i + r + 2], ins[i + r + 3]);
        for (int k = -8; k < 56; k++) {
            uintptr_t pg2 = 0, a2 = 0; uint32_t rd2 = 0; int k2 = 0;
            if (!adrpTarget(ins[i + k], tl + (i + k) * 4, pg2, rd2)) continue;
            if (!followAddr(ins, i + k, n, rd2, pg2, a2, k2)) continue;
            if ((a2 >= lo && a2 < hi) || !inImg(a2)) continue;
            uint64_t vm8 = 0, v0 = 0, vp8 = 0;
            rd(a2 - 8, vm8); rd(a2, v0); rd(a2 + 8, vp8);
            LF(@"   glob@%+d static=0x%lx RVA=0x%lx  [-8]=0x%016llx [0]=0x%016llx [+8]=0x%016llx",
               k, (unsigned long)(a2 - g_slide), (unsigned long)(a2 - g_base),
               (unsigned long long)vm8, (unsigned long long)v0, (unsigned long long)vp8);
        }
    }
    L(@"XREF: เจอ %d จุด แสดง %d (รายละเอียดอยู่ใน ue_dump.txt)", total, shown);
}

// ---------------- 主流程 ----------------
static void runDump(void) {
    @autoreleasepool {
        const struct mach_header_64* mh = (const struct mach_header_64*)_dyld_get_image_header(0);
        g_slide = _dyld_get_image_vmaddr_slide(0);
        g_base = (uintptr_t)mh;
        L(@"=== SCAN DUMP v3  base=%p ===", (void*)g_base);
        collectSegs(mh, g_slide);
        L(@"image %p - %p  (%zu 段)", (void*)g_imgLo, (void*)g_imgHi, g_segs.size());
        for (auto& s : g_segs)
            L(@"  seg %-18s %p  %.2f MB", s.nm, (void*)s.a, (double)s.sz / 1048576.0);

        // 1) 定位 GUObjectArray: 只扫 __DATA(含 CONST/DIRTY)
        std::vector<uint8_t> buf;
        std::vector<Cand> cands;
        uintptr_t watch = 0; uint32_t lastNum = 0;
        CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
        for (;;) {
            cands.clear();
            for (auto& s : g_segs) {
                if (strncmp(s.nm, "__DATA", 6) != 0) continue;
                readSeg(s, buf);
                auto c = findCands(buf, s.a);
                cands.insert(cands.end(), c.begin(), c.end());
            }
            double el = CFAbsoluteTimeGetCurrent() - t0;
            if (!cands.empty()) {
                Cand mx = *std::max_element(cands.begin(), cands.end(),
                                            [](const Cand& a, const Cand& b){ return a.nm < b.nm; });
                setStatus([NSString stringWithFormat:@"⏳ 已找到 GUObjectArray Num=%u  %.0fs", mx.nm, el]);
                if (mx.addr == watch && mx.nm == lastNum) break;
                watch = mx.addr; lastNum = mx.nm;
            } else {
                setStatus([NSString stringWithFormat:@"⏳ 搜索 GUObjectArray… %.0fs", el]);
            }
            if (el > 180) break;
            [NSThread sleepForTimeInterval:3.0];
        }
        L(@"candidates = %zu (waited %.0fs)", cands.size(), CFAbsoluteTimeGetCurrent() - t0);
        for (auto& c : cands)
            L(@"HIT __DATA  addr=%p Objs=%p Max=%u Num=%u MaxCh=%u NumCh=%u",
              (void*)c.addr, (void*)c.objs, c.mx, c.nm, c.mc, c.nc);
        if (cands.empty()) { L(@"!! GUObjectArray not found"); heapFallback(0); return; }

        // 2) 试 key
        setStatus(@"🔑 验证 key / 算法 / stride …");
        Cand bc = cands[0]; Cfg bcfg; bool ok = false;
        const uintptr_t kHintKeyOff = 0x62aeee0ULL;
        size_t lim = std::min<size_t>(cands.size(), 8);
        for (size_t i = 0; i < lim; i++) {
            Cfg c;
            L(@"-- cand#%zu objs=%p --", i, (void*)cands[i].objs);
            if (findCfg(cands[i].objs, g_base + kHintKeyOff, c)) {
                L(@"cand#%zu  score=%d  algo=%s shift=%d objMode=%d key=0x%016llx stride=0x%llx",
                  i, c.score, algoName(c.algo), c.shift, c.objMode,
                  (unsigned long long)c.key, (unsigned long long)c.stride);
                if (!ok || c.score > bcfg.score) { bc = cands[i]; bcfg = c; ok = true; }
            } else {
                L(@"cand#%zu: 高位剪枝后仍无解 (key 不是段内常量 / 算法不在此族内)", i);
            }
        }
        if (!ok) {
            uint64_t enc0 = 0; rd(bc.objs, enc0);
            L(@"!! 解密失败  enc chunk0 = 0x%016llx  high16=0x%04x", (unsigned long long)enc0,
              (unsigned)(enc0 >> 48));
            L(@"   结论: 纯 XOR 时 key 高 16 位必为 0x%04x; 若段内不存在该 qword,", (unsigned)(enc0 >> 48));
            L(@"         key 由代码运行时算出(与 base/slide 之类拼装), 需静态定位。");
            dumpReaderCode(bc.addr);
            L(@"-- Objs[] 原始 qword (MaxChunks=%u) --", bc.mc);
            for (uint32_t i = 0; i < std::max<uint32_t>(bc.mc, 4) && i < 8; i++) {
                uint64_t qv = 0;
                if (rd(bc.objs + (uintptr_t)i * 8, qv)) L(@"   Objs[%u] = 0x%016llx", i, (unsigned long long)qv);
            }
            heapFallback(bc.objs);
            Cfg sc;
            if (solveKnown(bc, sc)) { setStatus(@"📦 枚举对象…"); dumpObjects(bc, sc); }
            else L(@"=== DONE (fallback) ===");
            return;
        }
        L(@"USE  GUObjectArray=%p  Objs=%p  Num=%u  stride=0x%llx  algo=%s",
          (void*)bc.addr, (void*)bc.objs, bc.nm, (unsigned long long)bcfg.stride, algoName(bcfg.algo));

        // 3) 枚举
        setStatus(@"📦 枚举对象…");
        dumpObjects(bc, bcfg);
    }
}

// ======================= UI（沿用 v2） =======================
static UIWindow* keyWin(void) {
    for (UIScene* sc in UIApplication.sharedApplication.connectedScenes)
        if ([sc isKindOfClass:UIWindowScene.class])
            for (UIWindow* w in ((UIWindowScene*)sc).windows)
                if (w.isKeyWindow) return w;
    return UIApplication.sharedApplication.windows.firstObject;
}

static UILabel* g_status = nil;
static void setStatus(NSString* s) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (!s) { [g_status removeFromSuperview]; g_status = nil; return; }
        if (!g_status) {
            UIWindow* w = keyWin();
            if (!w) return;
            g_status = [[UILabel alloc] initWithFrame:CGRectMake(12, w.safeAreaInsets.top + 6, w.bounds.size.width - 24, 28)];
            g_status.backgroundColor = [UIColor colorWithWhite:0 alpha:0.75];
            g_status.textColor = [UIColor colorWithRed:0.3 green:1 blue:0.4 alpha:1];
            g_status.font = [UIFont fontWithName:@"Menlo" size:11];
            g_status.textAlignment = NSTextAlignmentCenter;
            g_status.layer.cornerRadius = 8;
            g_status.clipsToBounds = YES;
            g_status.userInteractionEnabled = NO;
            g_status.autoresizingMask = UIViewAutoresizingFlexibleWidth;
            [w addSubview:g_status];
        }
        g_status.text = s;
    });
}

@interface DumpPanelVC : UIViewController
@property (nonatomic, copy)   NSString* fullText;
@property (nonatomic, copy)   NSString* filePath;
@property (nonatomic, strong) UITextView* tv;
@property (nonatomic, strong) UIButton* btnCopy;
@property (nonatomic, assign) CGFloat fontSize;
@end

@implementation DumpPanelVC

static UIButton* makeBtn(NSString* title, UIColor* bg, id target, SEL sel) {
    UIButton* b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:title forState:UIControlStateNormal];
    [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont boldSystemFontOfSize:14];
    b.titleLabel.adjustsFontSizeToFitWidth = YES;
    b.titleLabel.minimumScaleFactor = 0.7;
    b.backgroundColor = bg;
    b.layer.cornerRadius = 10;
    [b.heightAnchor constraintEqualToConstant:42].active = YES;
    [b addTarget:target action:sel forControlEvents:UIControlEventTouchUpInside];
    return b;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.fontSize = 10;
    self.view.backgroundColor = [UIColor colorWithWhite:0.07 alpha:1];

    UILabel* title = [UILabel new];
    title.text = @"UE Dump v3";
    title.textColor = UIColor.whiteColor;
    title.font = [UIFont boldSystemFontOfSize:18];

    UILabel* sub = [UILabel new];
    sub.text = [NSString stringWithFormat:@"%lu 字符 · 长按文字可选择", (unsigned long)self.fullText.length];
    sub.textColor = [UIColor colorWithWhite:0.6 alpha:1];
    sub.font = [UIFont systemFontOfSize:11];

    UIStackView* titles = [[UIStackView alloc] initWithArrangedSubviews:@[title, sub]];
    titles.axis = UILayoutConstraintAxisVertical;
    titles.spacing = 2;

    UIButton* close = [UIButton buttonWithType:UIButtonTypeSystem];
    [close setTitle:@"✕" forState:UIControlStateNormal];
    [close setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    close.titleLabel.font = [UIFont systemFontOfSize:20 weight:UIFontWeightBold];
    close.backgroundColor = [UIColor colorWithWhite:0.22 alpha:1];
    close.layer.cornerRadius = 18;
    [close.widthAnchor constraintEqualToConstant:36].active = YES;
    [close.heightAnchor constraintEqualToConstant:36].active = YES;
    [close addTarget:self action:@selector(onClose) forControlEvents:UIControlEventTouchUpInside];

    UIStackView* header = [[UIStackView alloc] initWithArrangedSubviews:@[titles, close]];
    header.axis = UILayoutConstraintAxisHorizontal;
    header.alignment = UIStackViewAlignmentCenter;
    header.translatesAutoresizingMaskIntoConstraints = NO;

    self.btnCopy = makeBtn(@"📋 复制全部", [UIColor colorWithRed:0.12 green:0.55 blue:0.95 alpha:1], self, @selector(onCopy));
    UIButton* share = makeBtn(@"分享/导出", [UIColor colorWithWhite:0.25 alpha:1], self, @selector(onShare:));
    UIStackView* row1 = [[UIStackView alloc] initWithArrangedSubviews:@[self.btnCopy, share]];
    row1.axis = UILayoutConstraintAxisHorizontal;
    row1.spacing = 8;
    row1.distribution = UIStackViewDistributionFillEqually;

    UIColor* gray = [UIColor colorWithWhite:0.18 alpha:1];
    UIButton* fm = makeBtn(@"A−", gray, self, @selector(onFontMinus));
    UIButton* fp = makeBtn(@"A+", gray, self, @selector(onFontPlus));
    UIButton* top = makeBtn(@"⬆︎ 顶部", gray, self, @selector(onTop));
    UIButton* bot = makeBtn(@"⬇︎ 底部", gray, self, @selector(onBottom));
    UIStackView* row2 = [[UIStackView alloc] initWithArrangedSubviews:@[fm, fp, top, bot]];
    row2.axis = UILayoutConstraintAxisHorizontal;
    row2.spacing = 8;
    row2.distribution = UIStackViewDistributionFillEqually;

    UIStackView* bar = [[UIStackView alloc] initWithArrangedSubviews:@[header, row1, row2]];
    bar.axis = UILayoutConstraintAxisVertical;
    bar.spacing = 8;
    bar.translatesAutoresizingMaskIntoConstraints = NO;

    self.tv = [UITextView new];
    self.tv.translatesAutoresizingMaskIntoConstraints = NO;
    self.tv.backgroundColor = UIColor.blackColor;
    self.tv.textColor = [UIColor colorWithRed:0.3 green:1 blue:0.4 alpha:1];
    self.tv.font = [UIFont fontWithName:@"Menlo" size:self.fontSize];
    self.tv.editable = NO;
    self.tv.selectable = YES;
    self.tv.layer.cornerRadius = 10;
    self.tv.textContainerInset = UIEdgeInsetsMake(10, 8, 10, 8);
    self.tv.alwaysBounceVertical = YES;
    self.tv.text = [self displayText];

    [self.view addSubview:bar];
    [self.view addSubview:self.tv];
    UILayoutGuide* g = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [bar.topAnchor constraintEqualToAnchor:g.topAnchor constant:8],
        [bar.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:12],
        [bar.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-12],
        [self.tv.topAnchor constraintEqualToAnchor:bar.bottomAnchor constant:10],
        [self.tv.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:8],
        [self.tv.trailingAnchor constraintEqualToAnchor:g.trailingAnchor constant:-8],
        [self.tv.bottomAnchor constraintEqualToAnchor:g.bottomAnchor constant:-8],
    ]];
}

- (NSString*)displayText {
    const NSUInteger kMax = 30000;
    if (self.fullText.length <= kMax) return self.fullText;
    NSString* head = [self.fullText substringToIndex:kMax];
    NSRange nl = [head rangeOfString:@"\n" options:NSBackwardsSearch];
    if (nl.location != NSNotFound) head = [head substringToIndex:nl.location];
    return [head stringByAppendingFormat:@"\n\n… 已截断显示（共 %lu 字符）。点「复制全部」或「分享/导出」获取完整内容。",
            (unsigned long)self.fullText.length];
}

- (void)onCopy {
    UIPasteboard.generalPasteboard.string = self.fullText ?: @"";
    [[UINotificationFeedbackGenerator new] notificationOccurred:UINotificationFeedbackTypeSuccess];
    NSString* old = @"📋 复制全部";
    [self.btnCopy setTitle:@"✓ 已复制" forState:UIControlStateNormal];
    self.btnCopy.backgroundColor = [UIColor colorWithRed:0.15 green:0.65 blue:0.3 alpha:1];
    __weak DumpPanelVC* ws = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [ws.btnCopy setTitle:old forState:UIControlStateNormal];
        ws.btnCopy.backgroundColor = [UIColor colorWithRed:0.12 green:0.55 blue:0.95 alpha:1];
    });
}

- (void)onShare:(UIButton*)sender {
    NSArray* items = @[self.fullText ?: @""];
    if (self.filePath && [NSFileManager.defaultManager fileExistsAtPath:self.filePath])
        items = @[[NSURL fileURLWithPath:self.filePath]];
    UIActivityViewController* ac = [[UIActivityViewController alloc] initWithActivityItems:items applicationActivities:nil];
    ac.popoverPresentationController.sourceView = sender;
    ac.popoverPresentationController.sourceRect = sender.bounds;
    [self presentViewController:ac animated:YES completion:nil];
}

- (void)setFont:(CGFloat)s {
    self.fontSize = MAX(6, MIN(24, s));
    self.tv.font = [UIFont fontWithName:@"Menlo" size:self.fontSize];
}
- (void)onFontMinus { [self setFont:self.fontSize - 1]; }
- (void)onFontPlus  { [self setFont:self.fontSize + 1]; }
- (void)onTop    { [self.tv setContentOffset:CGPointMake(0, -self.tv.adjustedContentInset.top) animated:YES]; }
- (void)onBottom {
    CGFloat y = MAX(0, self.tv.contentSize.height - self.tv.bounds.size.height + self.tv.adjustedContentInset.bottom);
    [self.tv setContentOffset:CGPointMake(0, y) animated:YES];
}
- (void)onClose { [self dismissViewControllerAnimated:YES completion:nil]; }
@end

static void showPanel(NSString* fullText, NSString* path) {
    UIWindow* w = keyWin();
    if (!w) return;
    UIViewController* top = w.rootViewController;
    while (top.presentedViewController) top = top.presentedViewController;
    DumpPanelVC* vc = [DumpPanelVC new];
    vc.fullText = fullText;
    vc.filePath = path;
    vc.modalPresentationStyle = UIModalPresentationFullScreen;
    [top presentViewController:vc animated:YES completion:nil];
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
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            setStatus(@"⏳ UE Dump v3 启动…");
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
                runDump();
                if (g_fp) { fclose(g_fp); g_fp = NULL; }
                dispatch_async(dispatch_get_main_queue(), ^{
                    setStatus(nil);
                    showPanel(g_out, path);
                });
            });
        });
    }
}
