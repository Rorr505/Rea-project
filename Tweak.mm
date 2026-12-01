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
static int       g_ptrShift = -1;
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

        // ---- 破解 chunk 指针加密: 穷举 0x24eee0..0x24eef8 四个 key 的所有组合 ----
        {
            uint64_t kk[4] = {0, 0, 0, 0};
            if (rd(g_base + 0x62aeee0ULL, kk[0]) && rd(g_base + 0x62aeee8ULL, kk[1]) &&
                rd(g_base + 0x62aeef0ULL, kk[2]) && rd(g_base + 0x62aeef8ULL, kk[3])) {
                L(@"keys: [0]=%llx [1]=%llx [2]=%llx [3]=%llx",
                  (unsigned long long)kk[0], (unsigned long long)kk[1],
                  (unsigned long long)kk[2], (unsigned long long)kk[3]);
                uintptr_t enc = 0;
                if (rd(bObjs, enc)) {
                    L(@"enc chunk0 = 0x%llx", (unsigned long long)enc);
                    int hit = 0;
                    for (int mask = 1; mask < 16 && !hit; mask++) {
                        uint64_t K = 0;
                        for (int i = 0; i < 4; i++) if (mask >> i & 1) K ^= kk[i];
                        uintptr_t r = enc ^ (uintptr_t)K;
                        if (isHeap(r)) {
                            L(@"HIT xor mask=%d K=0x%llx -> chunk0=%p", mask,
                              (unsigned long long)K, (void*)r);
                            g_ptrKey = K; hit = 1;
                        }
                    }
                    for (int mask = 1; mask < 16 && !hit; mask++) {
                        uint64_t K = 0;
                        for (int i = 0; i < 4; i++) if (mask >> i & 1) K ^= kk[i];
                        int shifts[6] = {2, 62, 1, 63, 3, 61};
                        for (int q = 0; q < 6 && !hit; q++) {
                            int sh = shifts[q];
                            uint64_t rx = (enc << sh) | (enc >> (64 - sh));
                            uintptr_t r = (uintptr_t)(K ^ rx);
                            if (isHeap(r)) {
                                L(@"HIT rot%d mask=%d -> chunk0=%p", sh, mask, (void*)r);
                                g_ptrKey = K; g_ptrShift = sh; hit = 1;
                            }
                        }
                    }
                    if (!hit) {
                        // 打印所有组合的结果, 便于人工判断
                        for (int mask = 1; mask < 16; mask++) {
                            uint64_t K = 0;
                            for (int i = 0; i < 4; i++) if (mask >> i & 1) K ^= kk[i];
                            L(@"   mask=%2d K=0x%llx -> 0x%llx", mask,
                              (unsigned long long)K,
                              (unsigned long long)(enc ^ K));
                        }
                    }
                }
            } else {
                L(@"!! key 区不可读");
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
            uintptr_t chunk;
            if (g_ptrShift >= 0) {
                uint64_t rx = (chunkEnc << g_ptrShift) | (chunkEnc >> (64 - g_ptrShift));
                chunk = (uintptr_t)(g_ptrKey ^ rx);
            } else if (g_ptrKey) {
                chunk = chunkEnc ^ (uintptr_t)g_ptrKey;
            } else {
                chunk = chunkEnc;
            }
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
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(35 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            runDump();
            if (g_fp) { fclose(g_fp); g_fp = NULL; }
            showPanel(g_out, path);
        });
    }
}
