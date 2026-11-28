// UEDumper — Unreal Engine 4.23+/5 dumper for iOS (arm64)
// Finds GNames / GUObjectArray / GWorld, dumps Names + Objects, iOS-style UI, export via Files.
#import <UIKit/UIKit.h>
#import <mach/mach.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <sys/mman.h>
#include <vector>
#include <string>
#include <algorithm>
#include <functional>
#include <unordered_map>
#include <unordered_set>

typedef uint64_t u64;
enum { W_OFF = 1, W_NAMES = 2, W_OBJ = 4 };

static u64 gBase;
static void (^gLog)(NSString *);
#define LOG(...) do { if (gLog) gLog([NSString stringWithFormat:__VA_ARGS__]); } while (0)

// ---------- safe memory ----------
static bool rd(u64 a, void *b, size_t n) {
    vm_size_t o = 0;
    return vm_read_overwrite(mach_task_self(), (vm_address_t)a, n, (vm_address_t)b, &o) == KERN_SUCCESS && o == n;
}
template <class T> static T rv(u64 a) { T v{}; rd(a, &v, sizeof(T)); return v; }

// ---------- scan writable __DATA of main executable ----------
struct Seg { u64 a, n; };
static std::vector<Seg> dataSegs() {
    std::vector<Seg> out;
    auto *mh = (const mach_header_64 *)_dyld_get_image_header(0);
    intptr_t slide = _dyld_get_image_vmaddr_slide(0);
    auto *lc = (const load_command *)(mh + 1);
    for (uint32_t i = 0; i < mh->ncmds; i++, lc = (const load_command *)((const uint8_t *)lc + lc->cmdsize))
        if (lc->cmd == LC_SEGMENT_64) {
            auto *s = (const segment_command_64 *)lc;
            if (!strcmp(s->segname, "__DATA")) out.push_back({s->vmaddr + slide, s->vmsize});
        }
    return out;
}
// cb returns true to stop. p points to >= 32 readable bytes.
static void scanData(const std::function<bool(u64, const uint8_t *)> &cb) {
    const size_t CH = 1 << 20, PAD = 32;
    std::vector<uint8_t> buf(CH + PAD);
    for (auto &s : dataSegs())
        for (u64 off = 0; off < s.n; off += CH) {
            size_t want = (size_t)std::min<u64>(CH + PAD, s.n - off);
            if (!rd(s.a + off, buf.data(), want)) {
                memset(buf.data(), 0, want);
                for (size_t p = 0; p < want; p += 0x4000) rd(s.a + off + p, buf.data() + p, std::min<size_t>(0x4000, want - p));
            }
            for (size_t i = 0; i < CH && i + PAD <= want; i += 8)
                if (cb(s.a + off + i, buf.data() + i)) return;
        }
}

static u64 imageEnd() {
    auto *mh = (const mach_header_64 *)_dyld_get_image_header(0);
    intptr_t slide = _dyld_get_image_vmaddr_slide(0);
    auto *lc = (const load_command *)(mh + 1); u64 e = 0;
    for (uint32_t i = 0; i < mh->ncmds; i++, lc = (const load_command *)((const uint8_t *)lc + lc->cmdsize))
        if (lc->cmd == LC_SEGMENT_64) { auto *s = (const segment_command_64 *)lc; if (strcmp(s->segname, "__PAGEZERO")) e = std::max<u64>(e, s->vmaddr + s->vmsize + slide); }
    return e;
}
static size_t gRegs = 0, gBytes = 0;
// Scan every resident page of every readable region (mincore => untouched/reserved pages are never faulted in).
static void scanAll(const std::function<void(u64, const uint8_t *, size_t, size_t)> &cb) {
    const size_t CH = 1 << 20, PAD = 32;
    std::vector<uint8_t> buf(CH + PAD);
    u64 bLo = (u64)buf.data();
    const u64 PG = (u64)vm_page_size;
    vm_address_t addr = 0; gRegs = 0; gBytes = 0;
    auto readRange = [&](u64 rs, u64 re) {
        for (u64 off = rs; off < re; off += CH) {
            size_t want = (size_t)std::min<u64>(CH + PAD, re - off);
            if (rd(off, buf.data(), want)) { gBytes += want; cb(off, buf.data(), want, (size_t)std::min<u64>(CH, re - off)); }
        }
    };
    while (true) {
        vm_size_t size = 0; vm_region_extended_info_data_t ex; mach_msg_type_number_t cnt = VM_REGION_EXTENDED_INFO_COUNT; mach_port_t obj;
        if (vm_region_64(mach_task_self(), &addr, &size, VM_REGION_EXTENDED_INFO, (vm_region_info_t)&ex, &cnt, &obj) != KERN_SUCCESS) break;
        u64 start = addr, sz = size; addr += size;
        vm_region_basic_info_data_64_t bi; mach_msg_type_number_t bc = VM_REGION_BASIC_INFO_COUNT_64; vm_address_t a2 = (vm_address_t)start; vm_size_t s2 = 0;
        bool readable = vm_region_64(mach_task_self(), &a2, &s2, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&bi, &bc, &obj) == KERN_SUCCESS && (bi.protection & VM_PROT_READ);
        bool skip = !readable || sz < PG || sz > (64ULL << 30) || (start <= bLo && bLo < start + sz);
        if (!skip) {
            size_t np = (size_t)(sz / PG);
            gRegs++;
            if (ex.pages_swapped_out > 0 && sz <= (512ULL << 20)) {
                // compressed pages are NOT reported by mincore -> read the whole region (reading faults them back in)
                readRange(start, start + sz);
            } else {
                std::vector<char> vec(np);
                if (mincore((void *)start, (size_t)sz, vec.data()) == 0) {
                    size_t i = 0;
                    while (i < np) {
                        if (!(vec[i] & MINCORE_INCORE)) { i++; continue; }
                        size_t j = i; while (j < np && (vec[j] & MINCORE_INCORE)) j++;
                        readRange(start + (u64)i * PG, start + (u64)j * PG);
                        i = j;
                    }
                }
            }
        }
        if (!addr) break;
    }
}

// ---------- FNamePool ----------
static std::string entryStr(const uint8_t *p, int len, bool wide) {
    if (!wide) return std::string((const char *)p, len);
    NSString *s = [[NSString alloc] initWithBytes:p length:len * 2 encoding:NSUTF16LittleEndianStringEncoding];
    return s ? s.UTF8String : "?";
}
struct Names {
    u64 blocksA = 0; int shift = 6; uint32_t curBlock = 0, cursor = 0;
    std::vector<std::vector<uint8_t>> blocks;
    bool legacy = false; u64 chunksA = 0; int numEl = 0;
    mutable std::unordered_map<uint32_t, std::string> cache;
    // Legacy (UE 4.11-4.22): TNameEntryArray { FNameEntry** Chunks[128]; int NumElements; int NumChunks; }, 16384 per chunk,
    // FNameEntry { int32 Index; FNameEntry* HashNext; char Name[] } -> name at +0x10
    std::string getLegacy(uint32_t idx) const {
        auto it = cache.find(idx); if (it != cache.end()) return it->second;
        std::string r;
        u64 ch = rv<u64>(chunksA + (u64)(idx / 16384) * 8);
        u64 e = ch ? rv<u64>(ch + (u64)(idx % 16384) * 8) : 0;
        if (e) {
            int32_t id = rv<int32_t>(e); uint8_t b[258]; size_t got = 0;
            memset(b, 0, sizeof(b));
            for (size_t n : {(size_t)256, (size_t)64, (size_t)16}) if (rd(e + 0x10, b, n)) { got = n; break; }
            if (got) {
                if (!(id & 1)) r = std::string((const char *)b, strnlen((const char *)b, got));
                else { int l = 0; while (l < (int)got / 2 - 1 && (b[l * 2] || b[l * 2 + 1])) l++; r = entryStr(b, l, true); }
            }
        }
        cache[idx] = r; return r;
    }
    bool loadLegacy(u64 ca) {
        int ne = rv<int32_t>(ca + 0x400), nc = rv<int32_t>(ca + 0x404);
        if (ne < 1000 || ne > 0x200000 || nc < 1 || nc > 128) return false;
        legacy = true; chunksA = ca; numEl = ne; cache.clear();
        if (getLegacy(0) != "None") { legacy = false; return false; }
        return true;
    }
    // ba = address of Blocks[0] inside FNameEntryAllocator; CurrentBlock/Cursor sit right before it.
    bool load(u64 ba) {
        uint32_t cb = rv<uint32_t>(ba - 8), cur = rv<uint32_t>(ba - 4);
        if (cb > 8000 || cur > 0x20000) return false;
        std::vector<std::vector<uint8_t>> bl;
        for (uint32_t i = 0; i <= cb; i++) {
            u64 bp = rv<u64>(ba + (u64)i * 8);
            if (!bp) return false;
            std::vector<uint8_t> b(0x20000);
            if (!rd(bp, b.data(), b.size())) return false;
            bl.push_back(std::move(b));
        }
        if (memcmp(bl[0].data() + 2, "None", 4)) return false;
        uint16_t h = *(uint16_t *)bl[0].data();
        if ((h >> 6) == 4) shift = 6; else if ((h >> 1) == 4) shift = 1; else return false;
        blocks = std::move(bl); blocksA = ba; curBlock = cb; cursor = cur;
        return true;
    }
    // Signature-free loader: Blocks[] is read until the first null pointer. Caller sets `shift` beforehand and validates by reading names.
    bool loadRaw(u64 ba) {
        std::vector<std::vector<uint8_t>> bl;
        for (uint32_t i = 0; i < 8192; i++) {
            u64 bp = rv<u64>(ba + (u64)i * 8); if (!bp) break;
            if (bp < 0x100000000ULL || bp > 0x800000000000ULL) return false;
            std::vector<uint8_t> b(0x20000);
            if (!rd(bp, b.data(), b.size())) return false;
            bl.push_back(std::move(b));
        }
        if (bl.empty()) return false;
        uint32_t cur = rv<uint32_t>(ba - 4);
        blocks = std::move(bl); blocksA = ba; legacy = false; cache.clear();
        curBlock = (uint32_t)blocks.size() - 1; cursor = cur <= 0x20000 ? cur : 0x20000;
        return true;
    }
    std::string get(uint32_t idx) const {
        if (legacy) return getLegacy(idx);
        size_t bi = idx >> 16, off = (idx & 0xFFFF) * 2;
        if (bi >= blocks.size()) return "";
        const uint8_t *p = blocks[bi].data() + off;
        uint16_t h = *(const uint16_t *)p; int len = h >> shift; bool w = h & 1;
        if (off + 2 + (size_t)len * (w ? 2 : 1) > 0x20000) return "";
        return entryStr(p + 2, len, w);
    }
    size_t each(const std::function<void(uint32_t, const std::string &)> &f) const {
        size_t n = 0;
        if (legacy) { for (int i = 0; i < numEl; i++) { std::string s = getLegacy(i); if (!s.empty()) { f(i, s); n++; } } return n; }
        for (size_t b = 0; b < blocks.size(); b++) {
            size_t lim = (b == curBlock) ? cursor : 0x20000, off = 0;
            while (off + 2 <= lim) {
                const uint8_t *p = blocks[b].data() + off;
                uint16_t h = *(const uint16_t *)p; int len = h >> shift; bool w = h & 1;
                if (!len) break;
                size_t sz = (2 + (size_t)len * (w ? 2 : 1) + 1) & ~(size_t)1;
                if (off + sz > 0x20000) break;
                f((uint32_t)((b << 16) | (off / 2)), entryStr(p + 2, len, w)); n++;
                off += sz;
            }
        }
        return n;
    }
};

// ---------- GUObjectArray (chunked) ----------
struct OA { u64 objs, pre; int32_t max, num, maxCh, numCh; };
static bool plausibleOA(const OA &t) {
    if (t.objs < 0x100000000ULL || t.objs > 0x800000000000ULL || t.num < 1000 || t.num > t.max || t.max > 0x4000000) return false;
    if (t.maxCh < 1 || t.maxCh > 2048 || t.numCh < 1 || t.numCh > t.maxCh) return false;
    if (t.numCh < (t.num + 65535) / 65536) return false;   // preallocated arrays have NumChunks == MaxChunks
    u64 ch = rv<u64>(t.objs); uint8_t tmp[24];
    return ch && rd(ch, tmp, 24);
}
struct Obj { u64 addr; uint32_t idx, name, num; u64 cls, outer; };
struct Objects {
    std::vector<Obj> list; int num = 0;
    void add(std::vector<Obj> &l, const uint8_t *items, int cnt) {
        for (int j = 0; j < cnt; j++) {
            u64 o = *(const u64 *)(items + j * 24); if (!o) continue;
            uint8_t h[0x28]; if (!rd(o, h, 0x28)) continue;
            l.push_back({o, *(uint32_t *)(h + 0xC), *(uint32_t *)(h + 0x18), *(uint32_t *)(h + 0x1C), *(u64 *)(h + 0x10), *(u64 *)(h + 0x20)});
        }
    }
    // field = &FUObjectArray.ObjObjects (= GUObjectArray + 0x10). flat = FFixedUObjectArray (old UE4), else chunked.
    bool load(u64 field, bool flat) {
        std::vector<Obj> l; int n = 0;
        if (!flat) {
            OA t; if (!rd(field, &t, 32) || !plausibleOA(t)) return false;
            n = t.num;
            for (int ci = 0; ci < t.numCh; ci++) {
                u64 ch = rv<u64>(t.objs + ci * 8ULL); if (!ch) break;
                int cnt = std::min(65536, t.num - ci * 65536);
                if (cnt <= 0) break;
                std::vector<uint8_t> items((size_t)cnt * 24);
                if (rd(ch, items.data(), items.size())) add(l, items.data(), cnt);
            }
        } else {
            u64 objs = rv<u64>(field); int mx = rv<int32_t>(field + 8); n = rv<int32_t>(field + 12);
            if (objs < 0x100000000ULL || n < 1000 || n > mx || mx > 0x4000000) return false;
            for (int base = 0; base < n; base += 65536) {
                int cnt = std::min(65536, n - base);
                std::vector<uint8_t> items((size_t)cnt * 24);
                if (rd(objs + (u64)base * 24, items.data(), items.size())) add(l, items.data(), cnt);
            }
        }
        list = std::move(l); num = n;
        return !list.empty();
    }
};
static std::string nm(const Names &N, uint32_t c, uint32_t n) {
    std::string s = N.get(c); if (n) s += "_" + std::to_string(n - 1); return s;
}

static std::string findEngineVer() {
    auto *mh = (const mach_header_64 *)_dyld_get_image_header(0);
    intptr_t slide = _dyld_get_image_vmaddr_slide(0);
    auto *lc = (const load_command *)(mh + 1);
    const size_t CH = 4 << 20, PAD = 64;
    std::vector<uint8_t> buf(CH + PAD);
    for (uint32_t i = 0; i < mh->ncmds; i++, lc = (const load_command *)((const uint8_t *)lc + lc->cmdsize)) {
        if (lc->cmd != LC_SEGMENT_64) continue;
        auto *s = (const segment_command_64 *)lc;
        if (!strcmp(s->segname, "__PAGEZERO") || !s->filesize) continue;
        for (u64 off = 0; off < s->filesize; off += CH) {
            size_t want = (size_t)std::min<u64>(CH + PAD, s->filesize - off);
            if (!rd(s->vmaddr + slide + off, buf.data(), want)) continue;
            const char *p = (const char *)buf.data(); size_t left = want;
            while (left > 8 && (p = (const char *)memmem(p, left, "++UE", 4))) {
                if (p[4] == '4' || p[4] == '5') {
                    std::string r; for (int k = 0; k < 40 && p[k] >= 32 && p[k] < 127; k++) r += p[k];
                    return r;
                }
                p += 4; left = want - (size_t)(p - (const char *)buf.data());
            }
            static const char w16[] = {'+', 0, '+', 0, 'U', 0, 'E', 0};
            const char *q = (const char *)buf.data(); size_t lf = want;
            while (lf > 16 && (q = (const char *)memmem(q, lf, w16, 8))) {
                if ((q[8] == '4' || q[8] == '5') && q[9] == 0) {
                    std::string r; for (int k = 0; k < 80 && q[k + 1] == 0 && q[k] >= 32 && q[k] < 127; k += 2) r += q[k];
                    return r;
                }
                q += 8; lf = want - (size_t)(q - (const char *)buf.data());
            }
        }
    }
    return "";
}

static NSString *hexs(u64 a, size_t n) {
    std::vector<uint8_t> b(n); if (!rd(a, b.data(), n)) return @"(unreadable)";
    NSMutableString *h = [NSMutableString string];
    for (size_t i = 0; i < n; i++) [h appendFormat:@"%02X%@", b[i], (i % 8 == 7) ? @"  " : @" "];
    return h;
}

// Finds GUObjectArray without trusting layout heuristics:
// 1) the UClass "Class" is the only object whose ClassPrivate (+0x10) points to itself
// 2) every UClass has ClassPrivate == Class -> collect them (addr, index, name, outer)
// 3) find the FUObjectItem array that holds those pointers at index*24, then the Objects** that points to it, then the static field that points to that
static bool rescueObjects(Objects &O, u64 &objA, NSMutableString *extra) {
    u64 iend = imageEnd();
    std::vector<u64> selfs;
    LOG(@"Rescue 1/5: hunting the self-referencing UClass 'Class'...");
    scanAll([&](u64 a, const uint8_t *p, size_t n, size_t cap) {
        for (size_t i = 0; i + 0x20 <= n && i < cap; i += 8) {
            if (*(const u64 *)(p + i + 0x10) != a + i) continue;
            u64 vt = *(const u64 *)(p + i);
            if (vt >= gBase && vt < iend && selfs.size() < 50000) selfs.push_back(a + i);
        }
    });
    size_t rawSelfs = selfs.size();
    {   // a real UObject vtable starts with a pointer to code inside the image
        std::vector<u64> keep;
        for (u64 x : selfs) { u64 vt = rv<u64>(x), f0 = vt ? rv<u64>(vt) : 0; if (f0 >= gBase && f0 < iend) keep.push_back(x); }
        selfs = std::move(keep);
    }
    [extra appendFormat:@"\n=== RESCUE ===\nself-referencing objects: %zu raw, %zu with a vtable\n", rawSelfs, selfs.size()];
    for (size_t k = 0; k < selfs.size() && k < 8; k++) [extra appendFormat:@"  0x%llX  %@\n", selfs[k], hexs(selfs[k], 48)];
    if (selfs.empty()) return false;
    std::unordered_map<u64, size_t> selIdx; for (size_t k = 0; k < selfs.size(); k++) selIdx[selfs[k]] = k;
    u64 sLo = *std::min_element(selfs.begin(), selfs.end()), sHi = *std::max_element(selfs.begin(), selfs.end());

    LOG(@"Rescue 2/5: collecting UClass objects...");
    std::vector<std::vector<Obj>> per(selfs.size());
    scanAll([&](u64 a, const uint8_t *p, size_t n, size_t cap) {
        for (size_t i = 0x10; i + 0x18 <= n && i < cap; i += 8) {
            u64 v = *(const u64 *)(p + i);
            if (v < sLo || v > sHi) continue;
            auto it = selIdx.find(v); if (it == selIdx.end()) continue;
            {
                size_t k = it->second;
                const uint8_t *o = p + i - 0x10;
                u64 vt = *(const u64 *)o; uint32_t ix = *(const uint32_t *)(o + 0xC);
                if (vt < gBase || vt >= iend || ix >= 0x4000000) continue;
                per[k].push_back({a + i - 0x10, ix, *(const uint32_t *)(o + 0x18), *(const uint32_t *)(o + 0x1C), v, *(const u64 *)(o + 0x20)});
            }
        }
    });
    size_t best = 0; for (size_t k = 1; k < per.size(); k++) if (per[k].size() > per[best].size()) best = k;
    std::vector<Obj> &cl = per[best];
    [extra appendFormat:@"Class = 0x%llX with %zu UClass objects\n", selfs[best], cl.size()];
    for (size_t k = 0; k < cl.size() && k < 10; k++) [extra appendFormat:@"  obj 0x%llX idx=%u nameIdx=0x%X num=%u outer=0x%llX\n", cl[k].addr, cl[k].idx, cl[k].name, cl[k].num, cl[k].outer];
    if (cl.size() < 100) return false;

    // three objects from the most populated 64K chunk
    std::unordered_map<uint32_t, std::vector<size_t>> byChunk;
    for (size_t k = 0; k < cl.size(); k++) byChunk[cl[k].idx / 65536].push_back(k);
    uint32_t ci = 0; size_t bestN = 0; for (auto &kv : byChunk) if (kv.second.size() > bestN) { bestN = kv.second.size(); ci = kv.first; }
    auto &g = byChunk[ci]; if (g.size() < 3) return false;
    Obj o1 = cl[g[0]], o2 = cl[g[g.size() / 2]], o3 = cl[g.back()];
    if (o1.idx == o2.idx || o2.idx == o3.idx || o1.idx == o3.idx) return false;

    LOG(@"Rescue 3/5: locating the FUObjectItem array...");
    std::vector<u64> chunkBases;
    scanAll([&](u64 a, const uint8_t *p, size_t n, size_t cap) {
        for (size_t i = 0; i + 8 <= n && i < cap; i += 8) {
            if (*(const u64 *)(p + i) != o1.addr) continue;
            u64 d1 = (u64)(o1.idx % 65536) * 24, X = a + i; if (X < d1) continue;
            u64 cb = X - d1;
            if (rv<u64>(cb + (u64)(o2.idx % 65536) * 24) == o2.addr && rv<u64>(cb + (u64)(o3.idx % 65536) * 24) == o3.addr && chunkBases.size() < 8) chunkBases.push_back(cb);
        }
    });
    [extra appendFormat:@"FUObjectItem chunk bases found: %zu (chunk index %u)\n", chunkBases.size(), ci];
    if (chunkBases.empty()) return false;

    LOG(@"Rescue 4/5: locating Objects** ...");
    u64 cLo = *std::min_element(chunkBases.begin(), chunkBases.end()), cHi = *std::max_element(chunkBases.begin(), chunkBases.end());
    std::vector<std::pair<u64, u64>> objBases;
    scanAll([&](u64 a, const uint8_t *p, size_t n, size_t cap) {
        for (size_t i = 0; i + 8 <= n && i < cap; i += 8) {
            u64 v = *(const u64 *)(p + i); if (v < cLo || v > cHi) continue;
            for (u64 cb : chunkBases) if (v == cb && a + i >= (u64)ci * 8 && objBases.size() < 8) objBases.push_back({a + i - (u64)ci * 8, cb});
        }
    });
    [extra appendFormat:@"Objects** candidates: %zu\n", objBases.size()];
    if (objBases.empty()) return false;

    LOG(@"Rescue 5/5: locating static GUObjectArray field...");
    uint32_t maxIdx = 0; for (auto &o : cl) maxIdx = std::max(maxIdx, o.idx);
    auto loadChunks = [&](u64 base, int num) {
        std::vector<Obj> l;
        for (int c = 0; (int64_t)c * 65536 < num; c++) {
            u64 ch = rv<u64>(base + c * 8ULL); if (!ch) break;
            int cnt = std::min(65536, num - c * 65536);
            std::vector<uint8_t> items((size_t)cnt * 24);
            if (rd(ch, items.data(), items.size())) O.add(l, items.data(), cnt);
        }
        if (l.size() < 100) return false;
        O.list = std::move(l); O.num = num; return true;
    };
    for (auto &ob : objBases) {
        std::vector<u64> fields;
        scanData([&](u64 a, const uint8_t *p) { if (*(const u64 *)p == ob.first && fields.size() < 4) fields.push_back(a); return false; });
        [extra appendFormat:@"Objects**=0x%llX  static fields pointing to it: %zu\n", ob.first, fields.size()];
        for (u64 f : fields) {
            [extra appendFormat:@"  field +0x%llX -> GUObjectArray(+0x10 back) +0x%llX\n  raw@field-0x10: %@\n  raw@field    : %@\n", f - gBase, f - 0x10 - gBase, hexs(f - 0x10, 32), hexs(f, 32)];
            int mx = rv<int32_t>(f + 0x10), nu = rv<int32_t>(f + 0x14);
            int num = (nu >= 1000 && nu <= mx) ? nu : (int)((maxIdx / 65536 + 1) * 65536);
            if (loadChunks(ob.first, num)) { objA = f - 0x10; [extra appendFormat:@"GUObjectArray accepted: +0x%llX, %d objects (Num field %d)\n", objA - gBase, O.num, nu]; return true; }
        }
        // no static pointer found: still use the runtime Objects** so names can be derived
        int num = (int)((maxIdx / 65536 + 1) * 65536);
        if (loadChunks(ob.first, num)) { objA = ob.first; [extra appendString:@"No static GUObjectArray field found; objects loaded from runtime Objects** (offset below is NOT static)\n"]; return true; }
    }
    return false;
}

// ---------- main job ----------
static void doDump(int mode, u64 nOff, u64 oOff, NSString *dir) {
    gBase = (u64)_dyld_get_image_header(0);
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    LOG(@"Image base: 0x%llX", gBase);
    std::string ev = findEngineVer();
    LOG(@"Engine: %s", ev.empty() ? "(no ++UE string found - may not be UE)" : ev.c_str());
    Names N; Objects O; u64 blocksA = 0, objA = 0; int noneHits = 0, legHits = 0; size_t nCands = 0; u64 legRef = 0; bool legPtr = false; size_t heapB0 = 0, ptrHits = 0; NSMutableString *extra = [NSMutableString string];
    std::vector<std::pair<u64, bool>> cands;
    static const u64 lockSz[] = {0xD0, 0x10, 0x30, 0x28};   // Blocks[] offset inside pool: iOS(pthread_rwlock 200B), small lock, Android...
    if (nOff) for (u64 c : {gBase + nOff, rv<u64>(gBase + nOff)}) { if (!c) continue; for (u64 l : lockSz) if (N.load(c + l)) { blocksA = c + l; break; } if (blocksA) break; }
    if (nOff && !blocksA) for (u64 c : {gBase + nOff, rv<u64>(gBase + nOff)}) if (c && N.loadLegacy(c)) { blocksA = c; legRef = gBase + nOff; legPtr = c != gBase + nOff; break; }
    if (oOff) for (u64 c : {gBase + oOff, rv<u64>(gBase + oOff)}) { if (!c) continue; for (bool fl : {false, true}) if (O.load(c + 0x10, fl)) { objA = c; break; } if (objA) break; }
    if (nOff && !blocksA) LOG(@"! manual GNames offset invalid, scanning...");
    if (oOff && !objA) LOG(@"! manual GObjects offset invalid, scanning...");
    if (!blocksA || !objA) {
        auto segs = dataSegs(); u64 tot = 0; for (auto &s : segs) tot += s.n;
        LOG(@"Scanning __DATA: %zu seg, %llu MB (can take a while)...", segs.size(), tot >> 20);
        scanData([&](u64 a, const uint8_t *p) {
            if (!blocksA) {
                u64 v = *(const u64 *)p;
                if (v > 0x100000000ULL && v < 0x800000000000ULL && !(v & 7)) {
                    uint8_t h[6];
                    if (rd(v, h, 6) && !memcmp(h + 2, "None", 4)) {
                        uint16_t hh = *(uint16_t *)h;
                        if ((hh >> 6) == 4 || (hh >> 1) == 4) { noneHits++; if (N.load(a)) blocksA = a; }
                    }
                    if (!blocksA) {   // legacy TNameEntryArray: E = table embedded at a, P = pointer at a -> table
                        u64 x = rv<u64>(v); uint8_t n5[5];
                        if (x > 0x100000000ULL && x < 0x800000000000ULL) {
                            if (rd(x + 0x10, n5, 5) && !memcmp(n5, "None", 5)) { legHits++; if (N.loadLegacy(a)) { blocksA = a; legRef = a; legPtr = false; } }
                            if (!blocksA) {
                                u64 y = rv<u64>(x);
                                if (y > 0x100000000ULL && y < 0x800000000000ULL && rd(y + 0x10, n5, 5) && !memcmp(n5, "None", 5)) { legHits++; if (N.loadLegacy(v)) { blocksA = v; legRef = a; legPtr = true; } }
                            }
                        }
                    }
                }
            }
            if (!objA && cands.size() < 256) {
                if (plausibleOA(*(const OA *)p)) cands.push_back({a, false});
                else {
                    u64 o = *(const u64 *)p; int32_t mx = *(const int32_t *)(p + 8), nu = *(const int32_t *)(p + 12);
                    if (o > 0x100000000ULL && o < 0x800000000000ULL && !(o & 7) && nu >= 1000 && nu <= mx && mx <= 0x4000000) cands.push_back({a, true});
                }
            }
            return false;
        });
        nCands = cands.size();
        if (!blocksA) {   // fallback: name pool may live on the heap -> find block 0 by content ("None","ByteProperty"), then the pointer to it
            LOG(@"Static scan failed. Heap scan for name pool (can take a while)...");
            std::unordered_set<u64> b0; std::vector<u64> raw;
            scanAll([&](u64 a, const uint8_t *p, size_t n, size_t cap) {
                const uint8_t *q = p; size_t left = n;
                while (left >= 32 && (q = (const uint8_t *)memmem(q, left, "ByteProperty", 12))) {
                    size_t i = q - p;
                    if (i < cap && i + 26 <= n && !memcmp(q + 14, "IntProperty", 11)) { if (raw.size() < 16) raw.push_back(a + i); }
                    if (i < cap && i >= 8 && !memcmp(q - 6, "None", 4)) b0.insert(a + i - 8);
                    q++; left = n - (size_t)(q - p);
                }
            });
            heapB0 = b0.size(); LOG(@"Scanned %zu regions, %zu MB. Name block-0 candidates: %zu (raw sequence hits: %zu)", gRegs, gBytes >> 20, heapB0, raw.size());
            [extra appendFormat:@"Heap scan: %zu regions, %zu MB read; 'ByteProperty,IntProperty' sequence hits: %zu\n", gRegs, gBytes >> 20, raw.size()];
            for (u64 r : raw) [extra appendFormat:@"  sequence at runtime 0x%llX%@\n", r, (r >= gBase && r < imageEnd()) ? @" (inside the executable image)" : @" (heap)"];
            for (u64 b : b0) [extra appendFormat:@"  block-0 candidate: 0x%llX\n", b];
            if (!b0.empty()) {
                std::vector<u64> bv(b0.begin(), b0.end());
                scanAll([&](u64 a, const uint8_t *p, size_t n, size_t cap) {
                    if (blocksA) return;
                    for (size_t i = 0; i + 8 <= n && i < cap; i += 8) {
                        u64 v = *(const u64 *)(p + i);
                        if (v < 0x100000000ULL) continue;
                        for (u64 b : bv) if (v == b) { ptrHits++; if (N.load(a + i)) { blocksA = a + i; return; } }
                    }
                });
            }
            u64 iend = imageEnd();
            if (blocksA && (blocksA < gBase || blocksA >= iend)) {
                LOG(@"Name pool is on the heap; looking for the global pointer to it...");
                std::vector<u64> pv = {blocksA - 0xD0, blocksA - 0x10, blocksA - 0x30, blocksA - 0x28};
                [extra appendFormat:@"Name pool lives on the HEAP (Blocks[] at runtime 0x%llX), so GNames is a global pointer:\n", blocksA];
                int found = 0;
                scanData([&](u64 a, const uint8_t *p) {
                    u64 v = *(const u64 *)p;
                    for (size_t k = 0; k < pv.size(); k++) if (v == pv[k]) {
                        static const u64 L[] = {0xD0, 0x10, 0x30, 0x28};
                        [extra appendFormat:@"GNames global ptr      : 0x%llX  (pool = Blocks-0x%llX)\n", a - gBase, L[k]]; found++;
                    }
                    return found >= 8;
                });
                if (!found) [extra appendString:@"(no static pointer to the pool found; it may be reached some other way)\n"];
            }
        }
        auto good = [&](const Objects &t) {
            if (!blocksA) return false;
            int ok = 0, n = 0;
            for (auto &o : t.list) {
                if (n >= 100) break; n++;
                std::string s = N.get(o.name); bool pr = !s.empty();
                for (unsigned char ch : s) if (ch < 32 || ch > 126) { pr = false; break; }
                if (pr) ok++;
            }
            return n >= 20 && ok * 10 >= n * 9;
        };
        // Structural check (no names needed): every object's class chain must reach a UClass whose class is itself.
        auto structOK = [&](const Objects &t) {
            int ok = 0, n = 0;
            for (auto &o : t.list) {
                if (n >= 200) break; n++;
                u64 c = o.cls;
                for (int h = 0; h < 5 && c > 0x100000000ULL && c < 0x800000000000ULL; h++) {
                    u64 nx = rv<u64>(c + 0x10);
                    if (nx == c) { ok++; break; }
                    c = nx;
                }
            }
            return n >= 50 && ok * 10 >= n * 9;
        };
        std::stable_sort(cands.begin(), cands.end(), [](const std::pair<u64, bool> &a, const std::pair<u64, bool> &b) { return !a.second && b.second; });
        if (!objA) for (auto &c : cands) { Objects t; if (t.load(c.first, c.second) && (blocksA ? good(t) : structOK(t))) { O = std::move(t); objA = c.first - 0x10; break; } }

        if (!objA) { Objects t; u64 oa = 0; if (rescueObjects(t, oa, extra)) { O = std::move(t); objA = oa; } }

        // GNames fallback: find Blocks[] by checking that name indices of real UObjects resolve to readable ASCII names.
        if (!blocksA && objA) {
            LOG(@"GNames signature search failed -> deriving from %d live objects (scanning __DATA)...", O.num);
            std::vector<uint32_t> smp; std::unordered_set<uint32_t> seen;
            for (auto &o : O.list) { if (smp.size() >= 8) break; if (o.name && (o.name >> 16) == 0 && seen.insert(o.name).second) smp.push_back(o.name); }
            if (smp.size() >= 6) {
                auto sampleOK = [&](u64 bp, uint32_t idx, int sh) {
                    uint8_t b[66]; if (!rd(bp + (u64)(idx & 0xFFFF) * 2, b, sizeof b)) return false;
                    uint16_t h = *(uint16_t *)b; int len = h >> sh;
                    if ((h & 1) || len < 1 || len > 255) return false;
                    for (int k = 0; k < std::min(len, 62); k++) if (b[2 + k] < 32 || b[2 + k] > 126) return false;
                    return true;
                };
                scanData([&](u64 a, const uint8_t *p) {
                    u64 bp = *(const u64 *)p;
                    if (bp < 0x100000000ULL || bp > 0x800000000000ULL || (bp & 1)) return false;
                    for (int sh : {6, 1}) {
                        bool ok = true;
                        for (size_t k = 0; k < 6 && ok; k++) ok = sampleOK(bp, smp[k], sh);
                        if (!ok) continue;
                        Names t; t.shift = sh;
                        if (!t.loadRaw(a)) continue;
                        int okc = 0, n = 0;
                        for (auto &o : O.list) {
                            if (n >= 300) break; n++;
                            std::string str = t.get(o.name); bool pr = !str.empty();
                            for (unsigned char ch : str) if (ch < 32 || ch > 126) { pr = false; break; }
                            if (pr) okc++;
                        }
                        if (n >= 20 && okc * 10 >= n * 9) { N = std::move(t); blocksA = a; return true; }
                    }
                    return false;
                });
                if (blocksA) { LOG(@"GNames derived: Blocks[] at +0x%llX", blocksA - gBase); [extra appendString:@"GNames found by validating names of live UObjects (name pool has no standard 'None' signature in this build)\n"]; }
            } else LOG(@"Not enough block-0 names among objects to derive GNames");
        }
    }
    if (!blocksA || !objA) {
        LOG(@"Collecting diagnostics...");
        [extra appendString:@"\n=== DIAG objects ===\n"];
        for (size_t ci = 0; ci < cands.size() && ci < 6; ci++) {
            u64 f = cands[ci].first; bool fl = cands[ci].second;
            [extra appendFormat:@"cand field +0x%llX flat=%d\n  raw@field-0x10: %@\n  raw@field+0x10: %@\n", f - gBase, fl, hexs(f - 0x10, 32), hexs(f + 0x10, 32)];
            for (int mode2 = 0; mode2 < 3; mode2++) {
                u64 ff = mode2 == 2 ? f - 8 : f; bool flat2 = mode2 == 1 ? true : (mode2 == 2 ? false : fl);
                Objects t; bool ok = t.load(ff, flat2);
                [extra appendFormat:@"  try field=+0x%llX flat=%d -> load=%d items=%zu\n", ff - gBase, flat2, ok, t.list.size()];
                if (ok) for (size_t k = 0; k < t.list.size() && k < 3; k++) {
                    auto &o = t.list[k];
                    [extra appendFormat:@"    obj %@ cls=0x%llX name=0x%X outer=0x%llX | cls->cls=0x%llX\n", hexs(o.addr, 0x28), o.cls, o.name, o.outer, rv<u64>(o.cls + 0x10)];
                }
                if (ok) break;
            }
        }
        if (objA && !blocksA) {
            [extra appendString:@"\n=== DIAG live object name indices (first 24) ===\n"];
            for (size_t k = 0; k < O.list.size() && k < 24; k++) [extra appendFormat:@"  idx=%u nameIdx=0x%X num=%u\n", O.list[k].idx, O.list[k].name, O.list[k].num];
        }
        if (!blocksA) {
            [extra appendString:@"\n=== DIAG name strings in heap ===\n"];
            struct Nd { const char *s; size_t n; int cnt; std::vector<u64> at; };
            static const char w16b[] = {'B',0,'y',0,'t',0,'e',0,'P',0,'r',0,'o',0,'p',0,'e',0,'r',0,'t',0,'y',0};
            std::vector<Nd> nd = { {"ByteProperty", 12, 0, {}}, {w16b, 24, 0, {}}, {"/Script/CoreUObject", 19, 0, {}}, {"BoolProperty", 12, 0, {}} };
            scanAll([&](u64 a, const uint8_t *p, size_t n, size_t cap) {
                for (auto &d : nd) {
                    const uint8_t *q = p; size_t left = n;
                    while (left >= d.n && (q = (const uint8_t *)memmem(q, left, d.s, d.n))) {
                        size_t i = q - p; if (i >= cap) break;
                        d.cnt++; if (d.at.size() < (d.n == 12 && d.s[0] == 'B' && d.s[1] == 'y' ? 12 : 2)) d.at.push_back(a + i);
                        q++; left = n - (size_t)(q - p);
                    }
                }
            });
            const char *lbl[] = {"ByteProperty(ascii)", "ByteProperty(utf16)", "/Script/CoreUObject", "BoolProperty"};
            for (size_t k = 0; k < nd.size(); k++) {
                [extra appendFormat:@"%s: %d hits\n", lbl[k], nd[k].cnt];
                for (u64 h : nd[k].at) [extra appendFormat:@"  @0x%llX: %@\n", h, hexs(h - 16, 64)];
            }
        }
    }
    NSMutableString *off = [NSMutableString string];
    [off appendFormat:@"Image base (runtime): 0x%llX\nASLR slide: 0x%lX\nEngine: %s\n\n", gBase, (long)_dyld_get_image_vmaddr_slide(0), ev.empty() ? "(no ++UE string found)" : ev.c_str()];
    if (blocksA && N.legacy) {
        LOG(@"GNames (legacy UE<4.23): +0x%llX %@", legRef - gBase, legPtr ? @"(pointer to table)" : @"(table itself)");
        [off appendFormat:@"GNames (legacy TNameEntryArray, UE<4.23): 0x%llX  (%@)\nNum names: %d\n", legRef - gBase, legPtr ? @"global holds a pointer to the table" : @"table itself", N.numEl];
    } else if (blocksA) {
        LOG(@"Name Blocks[]: +0x%llX", blocksA - gBase);
        [off appendFormat:@"FNamePool Blocks[]  : 0x%llX  (runtime 0x%llX)\nGNames (iOS, rwlock 200B = Blocks-0xD0): 0x%llX\nGNames (if Blocks-0x10)               : 0x%llX\n", blocksA - gBase, blocksA, blocksA - 0xD0 - gBase, blocksA - 0x10 - gBase];
    } else { LOG(@"GNames not found (static None hits: new %d, legacy %d; heap block0: %zu, ptr hits: %zu)", noneHits, legHits, heapB0, ptrHits); [off appendFormat:@"GNames: NOT FOUND (static None hits: new-pool %d, legacy %d; heap block-0 candidates: %zu, pointers to them: %zu)\n", noneHits, legHits, heapB0, ptrHits]; }
    [off appendString:extra];
    if (objA) { LOG(@"GObjects: +0x%llX  (%d objs)", objA - gBase, O.num); [off appendFormat:@"GUObjectArray      : 0x%llX  (runtime 0x%llX)\nNum objects: %d\n", objA - gBase, objA, O.num]; }
    else {
        LOG(@"GObjects not verified (candidates: %zu)", nCands); [off appendFormat:@"GUObjectArray: NOT VERIFIED (candidates: %zu; accepted only when object names can be read)\n", nCands];
        for (size_t i = 0; i < cands.size() && i < 5; i++) [off appendFormat:@"  unverified candidate: 0x%llX%s\n", cands[i].first - 0x10 - gBase, cands[i].second ? " (flat)" : ""];
    }
    if (blocksA && !N.legacy) [off appendFormat:@"Name blocks: %zu, header len shift: %d (%@)\n", N.blocks.size(), N.shift, N.shift == 6 ? @"UE4.25+/UE5" : @"UE4.23-4.24"];
    [off appendString:@"\nUObject layout: vtable 0x0 | flags 0x8 | index 0xC | class 0x10 | name 0x18 | outer 0x20\n"];

    if (blocksA && objA) {
        std::unordered_map<u64, size_t> idx; for (size_t i = 0; i < O.list.size(); i++) idx[O.list[i].addr] = i;
        std::unordered_set<u64> worlds;
        for (auto &o : O.list) {
            auto it = idx.find(o.cls); if (it == idx.end()) continue;
            if (N.get(O.list[it->second].name) == "World" && N.get(o.name).rfind("Default__", 0) != 0) worlds.insert(o.addr);
        }
        std::vector<u64> hits;
        if (!worlds.empty() && (mode & W_OFF)) {
            LOG(@"Searching GWorld (%zu World objects)...", worlds.size());
            scanData([&](u64 a, const uint8_t *p) { if (worlds.count(*(const u64 *)p)) hits.push_back(a - gBase); return hits.size() > 16; });
        }
        [off appendString:@"\n"];
        for (u64 h : hits) { LOG(@"GWorld? : +0x%llX", h); [off appendFormat:@"GWorld candidate    : 0x%llX\n", h]; }
        if (hits.empty()) [off appendString:@"GWorld: no static pointer found (load a map first)\n"];

        if (mode & W_OBJ) {
            LOG(@"Writing Objects.txt...");
            FILE *f = fopen([dir stringByAppendingPathComponent:@"Objects.txt"].UTF8String, "w");
            for (auto &o : O.list) {
                auto ci = idx.find(o.cls);
                std::string cn = ci == idx.end() ? "?" : nm(N, O.list[ci->second].name, O.list[ci->second].num);
                std::string path = nm(N, o.name, o.num); u64 ou = o.outer;
                for (int d = 0; ou && d < 12; d++) {
                    auto it = idx.find(ou); if (it == idx.end()) break;
                    path = nm(N, O.list[it->second].name, O.list[it->second].num) + "." + path;
                    ou = O.list[it->second].outer;
                }
                fprintf(f, "[%07u] %s %s  0x%llX +0x%llX\n", o.idx, cn.c_str(), path.c_str(), o.addr, o.addr - gBase);
            }
            fclose(f);
        }
    }
    if ((mode & W_NAMES) && blocksA) {
        LOG(@"Writing Names.txt...");
        FILE *f = fopen([dir stringByAppendingPathComponent:@"Names.txt"].UTF8String, "w");
        size_t n = N.each([&](uint32_t i, const std::string &s) { fprintf(f, "[%07X] %s\n", i, s.c_str()); });
        fclose(f); LOG(@"%zu names", n);
    }
    [off appendString:@"\nModules:\n"];
    for (uint32_t i = 0; i < _dyld_image_count() && i < 400; i++) {
        const char *nmI = _dyld_get_image_name(i);
        if (!nmI || (!strstr(nmI, "/containers/") && !strstr(nmI, "/Bundle/"))) continue;
        [off appendFormat:@"0x%llX  %s\n", (u64)_dyld_get_image_header(i), nmI];
    }
    [off writeToFile:[dir stringByAppendingPathComponent:@"Offsets.txt"] atomically:YES encoding:NSUTF8StringEncoding error:nil];
    LOG(@"Done. Tap Export to save to Files.");
}

// ---------- iOS-style UI ----------
static UIWindow *keyWin() {
    for (UIScene *s in UIApplication.sharedApplication.connectedScenes)
        if ([s isKindOfClass:UIWindowScene.class] && s.activationState == UISceneActivationStateForegroundActive)
            for (UIWindow *w in ((UIWindowScene *)s).windows) if (w.isKeyWindow) return w;
    return UIApplication.sharedApplication.windows.firstObject;
}
static UIViewController *topVC() {
    UIViewController *v = keyWin().rootViewController;
    while (v.presentedViewController) v = v.presentedViewController;
    return v;
}

@interface UED : NSObject
@property (nonatomic, strong) UIView *panel;
@property (nonatomic, strong) UIButton *fab;
@property (nonatomic, strong) UITextView *log;
@property (nonatomic, strong) UITextField *fN, *fO;
@property (nonatomic, copy) NSString *dir;
@property (nonatomic) BOOL running;
@property (nonatomic, strong) UILabel *status;
@property (nonatomic, strong) UIActivityIndicatorView *spin;
@property (nonatomic, copy) NSArray<UIButton *> *btns;
+ (void)boot;
@end

static UED *gUI;

@implementation UED
+ (void)boot {
    UIWindow *w = keyWin();
    if (!w) { dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [UED boot]; }); return; }
    gUI = [UED new]; [gUI build:w];
}
static UIButton *mkBtn(NSString *t, UIColor *c, id tg, SEL s) {
    UIButton *b = [UIButton buttonWithType:UIButtonTypeSystem];
    [b setTitle:t forState:UIControlStateNormal];
    [b setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
    b.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightSemibold];
    b.backgroundColor = c; b.layer.cornerRadius = 12; b.layer.cornerCurve = kCACornerCurveContinuous;
    [b addTarget:tg action:s forControlEvents:UIControlEventTouchUpInside];
    return b;
}
static UITextField *mkField(NSString *ph) {
    UITextField *f = [UITextField new];
    f.attributedPlaceholder = [[NSAttributedString alloc] initWithString:ph attributes:@{NSForegroundColorAttributeName: [UIColor colorWithWhite:1 alpha:0.4]}];
    f.textColor = UIColor.whiteColor; f.backgroundColor = [UIColor colorWithWhite:1 alpha:0.12];
    f.layer.cornerRadius = 10; f.layer.cornerCurve = kCACornerCurveContinuous;
    f.autocapitalizationType = UITextAutocapitalizationTypeNone; f.autocorrectionType = UITextAutocorrectionTypeNo;
    f.font = [UIFont monospacedSystemFontOfSize:14 weight:UIFontWeightRegular];
    f.leftView = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 12, 1)]; f.leftViewMode = UITextFieldViewModeAlways;
    return f;
}
- (void)build:(UIWindow *)w {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    self.dir = [docs stringByAppendingPathComponent:@"UEDump"];
    CGFloat W = w.bounds.size.width, H = w.bounds.size.height;
    CGFloat pw = MIN(340, W - 24), ph = MIN(580, H - 60), pad = 16, iw = pw - 2 * pad;

    UIVisualEffectView *bl = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterialDark]];
    bl.frame = CGRectMake((W - pw) / 2, (H - ph) / 2, pw, ph);
    bl.layer.cornerRadius = 24; bl.layer.cornerCurve = kCACornerCurveContinuous; bl.clipsToBounds = YES;
    bl.hidden = YES; self.panel = bl; UIView *c = bl.contentView;
    [c addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:w action:@selector(endEditing:)]];

    UILabel *t = [[UILabel alloc] initWithFrame:CGRectMake(pad, 16, iw, 26)];
    t.text = @"UE Dumper"; t.textColor = UIColor.whiteColor; t.font = [UIFont systemFontOfSize:22 weight:UIFontWeightBold]; [c addSubview:t];
    UILabel *s = [[UILabel alloc] initWithFrame:CGRectMake(pad, 43, iw, 16)];
    s.text = @"Unreal Engine 4.23+ / 5 · arm64"; s.textColor = [UIColor colorWithWhite:1 alpha:0.55]; s.font = [UIFont systemFontOfSize:12]; [c addSubview:s];

    self.status = [[UILabel alloc] initWithFrame:CGRectMake(pad + iw - 150, 18, 150, 22)];
    self.status.text = @"Ready"; self.status.textAlignment = NSTextAlignmentRight; self.status.textColor = UIColor.systemGreenColor;
    self.status.font = [UIFont systemFontOfSize:14 weight:UIFontWeightSemibold]; [c addSubview:self.status];
    self.spin = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    self.spin.color = UIColor.whiteColor; self.spin.hidesWhenStopped = YES; self.spin.center = CGPointMake(pad + iw - 160, 29); [c addSubview:self.spin];

    self.fN = mkField(@"GNames offset (hex, blank = auto)"); self.fN.frame = CGRectMake(pad, 70, iw, 36); [c addSubview:self.fN];
    self.fO = mkField(@"GObjects offset (hex, blank = auto)"); self.fO.frame = CGRectMake(pad, 112, iw, 36); [c addSubview:self.fO];

    CGFloat bw = (iw - 10) / 2;
    UIButton *b1 = mkBtn(@"Scan Offsets", UIColor.systemBlueColor, self, @selector(bScan));
    UIButton *b2 = mkBtn(@"Dump All", UIColor.systemGreenColor, self, @selector(bAll));
    UIButton *b3 = mkBtn(@"Names", UIColor.systemIndigoColor, self, @selector(bNames));
    UIButton *b4 = mkBtn(@"Objects", UIColor.systemOrangeColor, self, @selector(bObjs));
    UIButton *b5 = mkBtn(@"Export to Files", [UIColor colorWithWhite:1 alpha:0.18], self, @selector(bExport));
    b1.frame = CGRectMake(pad, 158, bw, 42); b2.frame = CGRectMake(pad + bw + 10, 158, bw, 42);
    b3.frame = CGRectMake(pad, 208, bw, 42); b4.frame = CGRectMake(pad + bw + 10, 208, bw, 42);
    b5.frame = CGRectMake(pad, 258, iw, 42);
    for (UIView *v in @[b1, b2, b3, b4, b5]) [c addSubview:v];
    self.btns = @[b1, b2, b3, b4];

    self.log = [[UITextView alloc] initWithFrame:CGRectMake(pad - 4, 308, iw + 8, ph - 308 - 12)];
    self.log.backgroundColor = [UIColor colorWithWhite:0 alpha:0.45]; self.log.layer.cornerRadius = 10; self.log.editable = NO;
    self.log.textColor = UIColor.whiteColor; self.log.font = [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    self.log.attributedText = [[NSAttributedString alloc] initWithString:@"Ready.\n" attributes:@{NSFontAttributeName: [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular], NSForegroundColorAttributeName: UIColor.whiteColor}];
    [c addSubview:self.log];
    [w addSubview:bl];

    UIButton *f = [UIButton buttonWithType:UIButtonTypeSystem];
    f.frame = CGRectMake(W - 68, 110, 50, 50); f.backgroundColor = [UIColor.systemBlueColor colorWithAlphaComponent:0.92];
    f.layer.cornerRadius = 25; f.tintColor = UIColor.whiteColor;
    f.layer.shadowOpacity = 0.35; f.layer.shadowRadius = 8; f.layer.shadowOffset = CGSizeMake(0, 3);
    [f setImage:[UIImage systemImageNamed:@"scope"] forState:UIControlStateNormal];
    [f addTarget:self action:@selector(toggle) forControlEvents:UIControlEventTouchUpInside];
    [f addGestureRecognizer:[[UIPanGestureRecognizer alloc] initWithTarget:self action:@selector(pan:)]];
    [w addSubview:f]; self.fab = f;

    __weak UED *ws = self;
    gLog = ^(NSString *m) { dispatch_async(dispatch_get_main_queue(), ^{
        UED *u = ws; if (!u) return;
        NSMutableAttributedString *as = [[NSMutableAttributedString alloc] initWithAttributedString:u.log.attributedText];
        [as appendAttributedString:[[NSAttributedString alloc] initWithString:[m stringByAppendingString:@"\n"] attributes:@{NSFontAttributeName: [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular], NSForegroundColorAttributeName: UIColor.whiteColor}]];
        u.log.attributedText = as;
        [u.log scrollRangeToVisible:NSMakeRange(as.length, 0)]; }); };
}
- (void)pan:(UIPanGestureRecognizer *)g {
    UIView *v = g.view; CGPoint p = [g translationInView:v.superview];
    v.center = CGPointMake(v.center.x + p.x, v.center.y + p.y); [g setTranslation:CGPointZero inView:v.superview];
}
- (void)toggle {
    UIView *p = self.panel; [p.superview bringSubviewToFront:p]; [p.superview bringSubviewToFront:self.fab];
    if (p.hidden) { p.alpha = 0; p.hidden = NO; [UIView animateWithDuration:0.2 animations:^{ p.alpha = 1; }]; }
    else [UIView animateWithDuration:0.2 animations:^{ p.alpha = 0; } completion:^(BOOL d) { p.hidden = YES; }];
}
- (void)run:(int)mode {
    if (self.running) { LOG(@"Busy..."); return; }
    self.running = YES; [self.panel endEditing:YES];
    self.status.text = @"Running... keep app open"; self.status.textColor = UIColor.systemOrangeColor; [self.spin startAnimating];
    for (UIButton *b in self.btns) { b.enabled = NO; b.alpha = 0.4; }
    u64 n = strtoull(self.fN.text.UTF8String, NULL, 16), o = strtoull(self.fO.text.UTF8String, NULL, 16);
    NSString *dir = self.dir;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        doDump(mode, n, o, dir);
        dispatch_async(dispatch_get_main_queue(), ^{
            self.running = NO; [self.spin stopAnimating];
            self.status.text = @"DONE ✓"; self.status.textColor = UIColor.systemGreenColor;
            for (UIButton *b in self.btns) { b.enabled = YES; b.alpha = 1; }
            [[[UINotificationFeedbackGenerator alloc] init] notificationOccurred:UINotificationFeedbackTypeSuccess];
        });
    });
}
- (void)bScan { [self run:W_OFF]; }
- (void)bNames { [self run:W_OFF | W_NAMES]; }
- (void)bObjs { [self run:W_OFF | W_OBJ]; }
- (void)bAll { [self run:W_OFF | W_NAMES | W_OBJ]; }
- (void)bExport {
    NSMutableArray *urls = [NSMutableArray array];
    for (NSString *f in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:self.dir error:nil])
        [urls addObject:[NSURL fileURLWithPath:[self.dir stringByAppendingPathComponent:f]]];
    if (!urls.count) { LOG(@"No files yet — run a dump first."); return; }
    UIDocumentPickerViewController *pk = [[UIDocumentPickerViewController alloc] initForExportingURLs:urls asCopy:YES];
    [topVC() presentViewController:pk animated:YES completion:nil];
}
@end

__attribute__((constructor)) static void ued_init(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 6 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{ [UED boot]; });
}
