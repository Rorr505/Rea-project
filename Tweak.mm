// dumper.mm v2 — 在 __DATA 段内扫描 GUObjectArray（后台线程 / 自动找 key / 自动判定 stride）
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach/mach.h>
#include <string>
#include <vector>
#include <unordered_map>
#include <algorithm>

static uintptr_t g_base = 0, g_imgLo = 0, g_imgHi = 0;
static FILE* g_fp = NULL;
static NSMutableString* g_out = nil;

static void setStatus(NSString* s);   // 屏幕顶部进度条（定义在 UI 部分）

// L: 文件 + 屏幕(可复制)   LF: 只写文件（量大的内容）
static void emit(NSString* s, bool screen) {
    if (g_fp) { fprintf(g_fp, "%s\n", s.UTF8String); fflush(g_fp); }
    if (screen && g_out) { [g_out appendString:s]; [g_out appendString:@"\n"]; }
}
#define L(...)  emit([NSString stringWithFormat:__VA_ARGS__], true)
#define LF(...) emit([NSString stringWithFormat:__VA_ARGS__], false)

static inline bool sr(uintptr_t a, void* d, size_t n) {
    if (!a || a < 0x100000000ULL || (a >> 48) != 0) return false;
    vm_size_t got = 0;
    return vm_read_overwrite(mach_task_self(), (vm_address_t)a, (vm_size_t)n,
                             (vm_address_t)d, &got) == KERN_SUCCESS && got == (vm_size_t)n;
}
template <class T> static inline bool rd(uintptr_t a, T& v) { return sr(a, &v, sizeof(T)); }
static inline bool isHeap(uintptr_t v) { return v > 0x100000000ULL && (v >> 48) == 0 && (v & 7) == 0; }
static inline bool inImg(uintptr_t v)  { return v >= g_imgLo && v < g_imgHi; }

// ---------------- 指针解密 ----------------
struct Cfg { uint64_t key = 0; int shift = -1; int objMode = 0; uint64_t stride = 0x18; int score = -1; };

static inline uintptr_t decPtr(uintptr_t enc, uint64_t key, int shift) {
    if (shift >= 0) {
        uint64_t rx = ((uint64_t)enc << shift) | ((uint64_t)enc >> (64 - shift));
        return (uintptr_t)(key ^ rx);
    }
    return (uintptr_t)((uint64_t)enc ^ key);
}
// objMode: 0=不加密  1=只 XOR key  2=与 chunk 指针同一算法
static inline uintptr_t decObj(uintptr_t enc, const Cfg& c) {
    if (c.objMode == 1) return (uintptr_t)((uint64_t)enc ^ c.key);
    if (c.objMode == 2) return decPtr(enc, c.key, c.shift);
    return enc;
}

// 用「解出来的 object 真的像 UObject」来打分：vtable 在镜像内 + Class 指针在堆上
static int scoreCfg(uintptr_t objs, const Cfg& c) {
    uintptr_t enc0 = 0;
    if (!rd(objs, enc0) || !enc0) return -1;
    uintptr_t chunk = decPtr(enc0, c.key, c.shift);
    if (!isHeap(chunk)) return -1;
    int good = 0, seen = 0;
    for (uint32_t i = 0; i < 256 && seen < 64; i++) {
        uintptr_t oEnc = 0;
        if (!rd(chunk + (uintptr_t)i * c.stride, oEnc)) break;
        if (!oEnc) continue;
        seen++;
        uintptr_t o = decObj(oEnc, c), vt = 0, cls = 0;
        if (!isHeap(o)) continue;
        if (!rd(o, vt) || !inImg(vt)) continue;
        if (!rd(o + 0x10, cls) || !isHeap(cls)) continue;
        good++;
    }
    return (seen >= 8 && good * 5 >= seen * 4) ? good : -1;
}

// 在 __DATA 里穷举 key：任意 4 个相邻 qword 的 XOR 组合 × 6 种 rotate / 纯 XOR
static bool findCfg(uintptr_t objs, const std::vector<uint8_t>& buf, uintptr_t hintKeys, Cfg& best) {
    uintptr_t enc0 = 0;
    if (!rd(objs, enc0) || !enc0) return false;
    best = Cfg();
    int calls = 0;
    const int shifts[7] = {-1, 2, 62, 1, 63, 3, 61};
    auto tryKey = [&](uint64_t K, int shift) {
        if (!isHeap(decPtr(enc0, K, shift))) return;
        for (uint64_t st : {(uint64_t)0x18, (uint64_t)0x10})
            for (int om = 0; om < 3; om++) {
                if (calls++ > 40000) return;
                Cfg c; c.key = K; c.shift = shift; c.objMode = om; c.stride = st;
                int sc = scoreCfg(objs, c);
                if (sc > best.score) { c.score = sc; best = c; }
            }
    };
    tryKey(0, -1);                                    // 本来就没加密
    auto tryWindow = [&](const uint64_t* q) {
        for (int mask = 1; mask < 16; mask++) {
            uint64_t K = 0;
            for (int i = 0; i < 4; i++) if (mask >> i & 1) K ^= q[i];
            if (!K) continue;
            for (int si = 0; si < 7; si++) tryKey(K, shifts[si]);
        }
    };
    size_t n = buf.size() / 8;
    const uint64_t* q = (const uint64_t*)buf.data();
    for (size_t i = 0; i + 4 <= n && calls <= 40000; i++) tryWindow(q + i);
    if (hintKeys) {                                   // 可选: 旧版本已知 key 位置当作额外提示
        uint64_t kk[4];
        if (rd(hintKeys, kk[0]) && rd(hintKeys + 8, kk[1]) && rd(hintKeys + 16, kk[2]) && rd(hintKeys + 24, kk[3]))
            tryWindow(kk);
    }
    return best.score >= 0;
}

// ---------------- 扫描 GUObjectArray 候选 ----------------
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
        if (nm < 5000 || nm > 4000000) continue;
        if (mx < nm || mx > 4000000) continue;
        if (mx % 0x10000) continue;
        if (mc != mx / 0x10000) continue;
        if (nc != (nm + 0xFFFF) / 0x10000) continue;
        v.push_back({dStart + off, objs, mx, nm, mc, nc});
    }
    return v;
}

// 读 __DATA；某页不可读就补 0 继续，不再整段中断
static size_t readData(uintptr_t dStart, size_t sz, std::vector<uint8_t>& buf) {
    buf.assign(sz, 0);
    size_t badPages = 0;
    for (size_t off = 0; off < sz; ) {
        size_t chunk = std::min<size_t>(1u << 20, sz - off);
        vm_size_t got = 0;
        if (vm_read_overwrite(mach_task_self(), (vm_address_t)(dStart + off), (vm_size_t)chunk,
                              (vm_address_t)(buf.data() + off), &got) != KERN_SUCCESS) {
            for (size_t p = 0; p < chunk; p += 0x4000) {
                size_t m = std::min<size_t>(0x4000, chunk - p);
                vm_size_t g2 = 0;
                if (vm_read_overwrite(mach_task_self(), (vm_address_t)(dStart + off + p), (vm_size_t)m,
                                      (vm_address_t)(buf.data() + off + p), &g2) != KERN_SUCCESS) badPages++;
            }
        }
        off += chunk;
    }
    return badPages;
}

static void runDump(void) {
    @autoreleasepool {
        g_base = (uintptr_t)_dyld_get_image_header(0);
        const struct mach_header_64* mh = (const struct mach_header_64*)_dyld_get_image_header(0);
        intptr_t slide = _dyld_get_image_vmaddr_slide(0);
        L(@"=== SCAN DUMP v2  base=%p ===", (void*)g_base);

        uintptr_t dStart = 0, dEnd = 0;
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
                if (strncmp(sg->segname, "__DATA", 6) == 0 && strcmp(sg->segname, "__DATA_CONST") != 0
                    && strcmp(sg->segname, "__DATA_DIRTY") != 0) {
                    dStart = (uintptr_t)(sg->vmaddr + slide);
                    dEnd = dStart + (uintptr_t)sg->vmsize;
                }
            }
            p += lc->cmdsize;
        }
        L(@"image %p - %p", (void*)g_imgLo, (void*)g_imgHi);
        L(@"__DATA %p - %p  (%.1f MB)", (void*)dStart, (void*)dEnd, (double)(dEnd - dStart) / 1048576.0);
        if (!dStart || dEnd <= dStart) { L(@"!! no __DATA"); return; }
        size_t sz = (size_t)(dEnd - dStart);

        // ---- 1) 等游戏加载: 轮询到 Num 连续两次不变 (最多 150 秒) ----
        std::vector<uint8_t> buf;
        std::vector<Cand> cands;
        uintptr_t watch = 0; uint32_t lastNum = 0; int stable = 0;
        CFAbsoluteTime t0 = CFAbsoluteTimeGetCurrent();
        for (;;) {
            size_t bad = readData(dStart, sz, buf);
            cands = findCands(buf, dStart);
            double el = CFAbsoluteTimeGetCurrent() - t0;
            if (!cands.empty()) {
                Cand mx = *std::max_element(cands.begin(), cands.end(),
                                            [](const Cand& a, const Cand& b){ return a.nm < b.nm; });
                stable = (mx.addr == watch && mx.nm == lastNum) ? stable + 1 : 0;
                watch = mx.addr; lastNum = mx.nm;
                setStatus([NSString stringWithFormat:@"⏳ 等待加载稳定… Num=%u (%d/1) %.0fs", mx.nm, stable, el]);
                if (stable >= 1) break;
            } else {
                setStatus([NSString stringWithFormat:@"⏳ 搜索 GUObjectArray… %.0fs  (坏页 %zu)", el, bad]);
            }
            if (el > 150) break;
            [NSThread sleepForTimeInterval:3.0];
        }
        L(@"candidates = %zu (waited %.0fs)", cands.size(), CFAbsoluteTimeGetCurrent() - t0);
        for (auto& c : cands)
            L(@"HIT __DATA+0x%lx  Objs=%p Max=%u Num=%u MaxCh=%u NumCh=%u",
              (unsigned long)(c.addr - dStart), (void*)c.objs, c.mx, c.nm, c.mc, c.nc);
        if (cands.empty()) { L(@"!! GUObjectArray not found"); return; }

        // ---- 2) 对每个候选验证 key / stride, 取得分最高者 ----
        setStatus(@"🔑 正在验证 key / stride …");
        Cand bc = cands[0]; Cfg bcfg; bool ok = false;
        const uintptr_t kHintKeyOff = 0x62aeee0ULL;   // 仅作额外提示, 找不到也不影响
        size_t lim = std::min<size_t>(cands.size(), 8);
        for (size_t i = 0; i < lim; i++) {
            Cfg c;
            if (findCfg(cands[i].objs, buf, g_base + kHintKeyOff, c)) {
                L(@"cand#%zu score=%d key=0x%llx shift=%d objMode=%d stride=0x%llx", i, c.score,
                  (unsigned long long)c.key, c.shift, c.objMode, (unsigned long long)c.stride);
                if (!ok || c.score > bcfg.score) { bc = cands[i]; bcfg = c; ok = true; }
            } else L(@"cand#%zu: 没有任何配置能解出像 UObject 的数据", i);
        }
        if (!ok) {
            L(@"!! 解密失败 (key 可能不在 __DATA / 加密算法不同), 下面是 chunk0 原始数据供分析");
            uintptr_t enc0 = 0; rd(bc.objs, enc0);
            L(@"enc chunk0 = 0x%llx", (unsigned long long)enc0);
            return;
        }
        L(@"USE  GUObjectArray=%p  Objs=%p  Num=%u  stride=0x%llx", (void*)bc.addr, (void*)bc.objs,
          bc.nm, (unsigned long long)bcfg.stride);

        // ---- 3) 枚举对象 (按 chunk 批量读, 不再逐个 vm_read item) ----
        uint32_t num = bc.nm, nchunks = bc.nc;
        { uint32_t cur = 0; if (rd(bc.addr + 0x24, cur) && cur >= num && cur <= bc.mx) num = cur; }
        std::unordered_map<uintptr_t, int> hist;
        std::unordered_map<uintptr_t, uintptr_t> sample, sampleVt;
        std::vector<uint8_t> cbuf;
        int n = 0, rejected = 0, badChunks = 0;
        L(@"---- OBJECTS (前 200 个; 全部写入 ue_dump.txt) ----");
        for (uint32_t ci = 0; ci < nchunks; ci++) {
            setStatus([NSString stringWithFormat:@"📦 枚举对象 chunk %u/%u  已得 %d", ci + 1, nchunks, n]);
            uintptr_t enc = 0;
            if (!rd(bc.objs + (uintptr_t)ci * 8, enc) || !enc) continue;
            uintptr_t chunk = decPtr(enc, bcfg.key, bcfg.shift);
            if (!isHeap(chunk)) { badChunks++; continue; }
            uint32_t cnt = std::min<uint32_t>(0x10000, num - ci * 0x10000);
            cbuf.assign((size_t)cnt * bcfg.stride, 0);
            if (!sr(chunk, cbuf.data(), cbuf.size())) { badChunks++; LF(@"chunk %u 读取失败 @%p", ci, (void*)chunk); continue; }
            for (uint32_t j = 0; j < cnt; j++) {
                uintptr_t oEnc = *(uintptr_t*)(cbuf.data() + (size_t)j * bcfg.stride);
                if (!oEnc) continue;
                uintptr_t o = decObj(oEnc, bcfg);
                uint8_t b[0x28];
                if (!isHeap(o) || !sr(o, b, sizeof b)) { rejected++; continue; }
                uintptr_t vt  = *(uintptr_t*)(b + 0x00);
                uintptr_t cls = *(uintptr_t*)(b + 0x10);
                uint32_t  ni  = *(uint32_t*)(b + 0x18);
                uintptr_t out = *(uintptr_t*)(b + 0x20);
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
        std::sort(v.begin(), v.end(), [](auto& a, auto& b){ return a.second > b.second; });
        L(@"---- CLASS HISTOGRAM (vt = vtable 相对 base 的 RVA, 跨次运行稳定) ----");
        for (size_t i = 0; i < v.size() && i < 120; i++)
            L(@"  cls=%p  count=%d  sample=%p  vt=+0x%lx", (void*)v[i].first, v[i].second,
              (void*)sample[v[i].first], (unsigned long)(sampleVt[v[i].first] - g_base));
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


// ======================= UI =======================
@interface DumpPanelVC : UIViewController
@property (nonatomic, copy)   NSString* fullText;     // 全文（复制/分享用）
@property (nonatomic, copy)   NSString* filePath;     // ue_dump.txt
@property (nonatomic, strong) UITextView* tv;
@property (nonatomic, strong) UIButton* copyBtn;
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
    UIColor* bgDark = [UIColor colorWithWhite:0.07 alpha:1];
    self.view.backgroundColor = bgDark;

    // 顶部标题栏
    UILabel* title = [UILabel new];
    title.text = @"UE Dump";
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

    // 第一行按钮：复制(主) + 分享
    self.copyBtn = makeBtn(@"📋 复制全部", [UIColor colorWithRed:0.12 green:0.55 blue:0.95 alpha:1], self, @selector(onCopy));
    UIButton* share = makeBtn(@"分享/导出", [UIColor colorWithWhite:0.25 alpha:1], self, @selector(onShare:));
    UIStackView* row1 = [[UIStackView alloc] initWithArrangedSubviews:@[self.copyBtn, share]];
    row1.axis = UILayoutConstraintAxisHorizontal;
    row1.spacing = 8;
    row1.distribution = UIStackViewDistributionFillEqually;

    // 第二行：字号 / 跳转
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

    // 文本区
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

// 屏幕只显示前 30000 字符以保证流畅；复制/分享始终是全文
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
    [self.copyBtn setTitle:@"✓ 已复制" forState:UIControlStateNormal];
    self.copyBtn.backgroundColor = [UIColor colorWithRed:0.15 green:0.65 blue:0.3 alpha:1];
    __weak DumpPanelVC* ws = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.5 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        [ws.copyBtn setTitle:old forState:UIControlStateNormal];
        ws.copyBtn.backgroundColor = [UIColor colorWithRed:0.12 green:0.55 blue:0.95 alpha:1];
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
        // 10 秒后开始, 之后全部在后台线程运行, 不再卡住游戏主线程
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            setStatus(@"⏳ UE Dump 启动…");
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
