// UEDumper — Unreal Engine 4.23+/5 dumper for iOS (arm64)
// Finds GNames / GUObjectArray / GWorld, dumps Names + Objects, iOS-style UI, export via Files.
#import <UIKit/UIKit.h>
#import <mach/mach.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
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

// ---------- FNamePool ----------
static std::string entryStr(const uint8_t *p, int len, bool wide) {
    if (!wide) return std::string((const char *)p, len);
    NSString *s = [[NSString alloc] initWithBytes:p length:len * 2 encoding:NSUTF16LittleEndianStringEncoding];
    return s ? s.UTF8String : "?";
}
struct Names {
    u64 pool = 0; int shift = 6; uint32_t curBlock = 0, cursor = 0;
    std::vector<std::vector<uint8_t>> blocks;
    bool load(u64 p) {
        uint32_t cb = rv<uint32_t>(p + 8), cur = rv<uint32_t>(p + 12);
        if (cb > 8000 || cur > 0x20000) return false;
        std::vector<std::vector<uint8_t>> bl;
        for (uint32_t i = 0; i <= cb; i++) {
            u64 bp = rv<u64>(p + 0x10 + i * 8);
            if (!bp) return false;
            std::vector<uint8_t> b(0x20000);
            if (!rd(bp, b.data(), b.size())) return false;
            bl.push_back(std::move(b));
        }
        if (memcmp(bl[0].data() + 2, "None", 4)) return false;
        uint16_t h = *(uint16_t *)bl[0].data();
        if ((h >> 6) == 4) shift = 6; else if ((h >> 1) == 4) shift = 1; else return false;
        blocks = std::move(bl); pool = p; curBlock = cb; cursor = cur;
        return true;
    }
    std::string get(uint32_t idx) const {
        size_t bi = idx >> 16, off = (idx & 0xFFFF) * 2;
        if (bi >= blocks.size()) return "";
        const uint8_t *p = blocks[bi].data() + off;
        uint16_t h = *(const uint16_t *)p; int len = h >> shift; bool w = h & 1;
        if (off + 2 + (size_t)len * (w ? 2 : 1) > 0x20000) return "";
        return entryStr(p + 2, len, w);
    }
    size_t each(const std::function<void(uint32_t, const std::string &)> &f) const {
        size_t n = 0;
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
    if (t.objs < 0x100000000ULL || t.num < 1000 || t.num > t.max || t.max > 0x2000000) return false;
    if (t.maxCh < 1 || t.maxCh > 1024 || t.numCh < 1 || t.numCh > t.maxCh) return false;
    if (t.max % 65536 || t.numCh != (t.num + 65535) / 65536) return false;
    u64 ch = rv<u64>(t.objs); uint8_t tmp[24];
    return ch && rd(ch, tmp, 24);
}
struct Obj { u64 addr; uint32_t idx, name, num; u64 cls, outer; };
struct Objects {
    std::vector<Obj> list; int num = 0;
    bool load(u64 field) {   // field = &FUObjectArray.ObjObjects (= GUObjectArray + 0x10)
        OA t; if (!rd(field, &t, 32) || !plausibleOA(t)) return false;
        std::vector<Obj> l;
        for (int ci = 0; ci < t.numCh; ci++) {
            u64 ch = rv<u64>(t.objs + ci * 8ULL); if (!ch) break;
            int cnt = std::min(65536, t.num - ci * 65536);
            std::vector<uint8_t> items((size_t)cnt * 24);
            if (!rd(ch, items.data(), items.size())) continue;
            for (int j = 0; j < cnt; j++) {
                u64 o = *(u64 *)(items.data() + j * 24); if (!o) continue;
                uint8_t h[0x28]; if (!rd(o, h, 0x28)) continue;
                l.push_back({o, *(uint32_t *)(h + 0xC), *(uint32_t *)(h + 0x18), *(uint32_t *)(h + 0x1C), *(u64 *)(h + 0x10), *(u64 *)(h + 0x20)});
            }
        }
        list = std::move(l); num = t.num;
        return !list.empty();
    }
};
static std::string nm(const Names &N, uint32_t c, uint32_t n) {
    std::string s = N.get(c); if (n) s += "_" + std::to_string(n - 1); return s;
}

// ---------- main job ----------
static void doDump(int mode, u64 nOff, u64 oOff, NSString *dir) {
    gBase = (u64)_dyld_get_image_header(0);
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    LOG(@"Image base: 0x%llX", gBase);
    Names N; Objects O; u64 poolA = 0, objA = 0;
    if (nOff) for (u64 c : {gBase + nOff, rv<u64>(gBase + nOff)}) if (c && N.load(c)) { poolA = c; break; }
    if (oOff) for (u64 c : {gBase + oOff, rv<u64>(gBase + oOff)}) if (c && O.load(c + 0x10)) { objA = c; break; }
    if (nOff && !poolA) LOG(@"! manual GNames offset invalid, scanning...");
    if (oOff && !objA) LOG(@"! manual GObjects offset invalid, scanning...");
    if (!poolA || !objA) {
        LOG(@"Scanning __DATA (can take a while)...");
        scanData([&](u64 a, const uint8_t *p) {
            if (!poolA) {
                u64 v = *(const u64 *)p;
                if (v > 0x100000000ULL && v < 0x800000000000ULL && !(v & 0xF)) {
                    uint8_t h[6];
                    if (rd(v, h, 6) && !memcmp(h + 2, "None", 4)) {
                        uint16_t hh = *(uint16_t *)h;
                        if ((hh >> 6) == 4 || (hh >> 1) == 4) { Names t; if (t.load(a - 0x10)) { N = std::move(t); poolA = a - 0x10; } }
                    }
                }
            }
            if (!objA && plausibleOA(*(const OA *)p)) { Objects t; if (t.load(a)) { O = std::move(t); objA = a - 0x10; } }
            return poolA && objA;
        });
    }
    NSMutableString *off = [NSMutableString string];
    [off appendFormat:@"Image base (runtime): 0x%llX\nASLR slide: 0x%lX\n\n", gBase, (long)_dyld_get_image_vmaddr_slide(0)];
    if (poolA) { LOG(@"GNames  : +0x%llX", poolA - gBase); [off appendFormat:@"GNames (FNamePool)  : 0x%llX  (runtime 0x%llX)\n", poolA - gBase, poolA]; }
    else { LOG(@"GNames not found"); [off appendString:@"GNames: NOT FOUND\n"]; }
    if (objA) { LOG(@"GObjects: +0x%llX  (%d objs)", objA - gBase, O.num); [off appendFormat:@"GUObjectArray      : 0x%llX  (runtime 0x%llX)\nNum objects: %d\n", objA - gBase, objA, O.num]; }
    else { LOG(@"GObjects not found"); [off appendString:@"GUObjectArray: NOT FOUND\n"]; }
    if (poolA) [off appendFormat:@"Name blocks: %zu, header len shift: %d (%@)\n", N.blocks.size(), N.shift, N.shift == 6 ? @"UE4.25+/UE5" : @"UE4.23-4.24"];
    [off appendString:@"\nUObject layout: vtable 0x0 | flags 0x8 | index 0xC | class 0x10 | name 0x18 | outer 0x20\n"];

    if (poolA && objA) {
        std::unordered_map<u64, size_t> idx; for (size_t i = 0; i < O.list.size(); i++) idx[O.list[i].addr] = i;
        // GWorld candidates
        std::unordered_set<u64> worlds;
        for (auto &o : O.list) {
            auto it = idx.find(o.cls); if (it == idx.end()) continue;
            auto &c = O.list[it->second];
            if (N.get(c.name) == "World" && N.get(o.name).rfind("Default__", 0) != 0) worlds.insert(o.addr);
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
                    path = nm(N, O.list[it->second].name, O.list[it->second].num) + (d == 0 && path.size() && ou ? "." : ".") + path;
                    ou = O.list[it->second].outer;
                }
                fprintf(f, "[%07u] %s %s  0x%llX +0x%llX\n", o.idx, cn.c_str(), path.c_str(), o.addr, o.addr - gBase);
            }
            fclose(f);
        }
    }
    if ((mode & W_NAMES) && poolA) {
        LOG(@"Writing Names.txt...");
        FILE *f = fopen([dir stringByAppendingPathComponent:@"Names.txt"].UTF8String, "w");
        size_t n = N.each([&](uint32_t i, const std::string &s) { fprintf(f, "[%07X] %s\n", i, s.c_str()); });
        fclose(f); LOG(@"%zu names", n);
    }
    // loaded modules
    [off appendString:@"\nModules:\n"];
    for (uint32_t i = 0; i < _dyld_image_count() && i < 400; i++) {
                const char *nmI = _dyld_get_image_name(i); if (!nmI || (!strstr(nmI, "/containers/") && !strstr(nmI, "/Bundle/"))) continue;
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
    CGFloat pw = MIN(340, W - 24), ph = MIN(480, H - 80), pad = 16, iw = pw - 2 * pad;

    UIVisualEffectView *bl = [[UIVisualEffectView alloc] initWithEffect:[UIBlurEffect effectWithStyle:UIBlurEffectStyleSystemThinMaterialDark]];
    bl.frame = CGRectMake((W - pw) / 2, (H - ph) / 2, pw, ph);
    bl.layer.cornerRadius = 24; bl.layer.cornerCurve = kCACornerCurveContinuous; bl.clipsToBounds = YES;
    bl.hidden = YES; self.panel = bl; UIView *c = bl.contentView;
    [c addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:w action:@selector(endEditing:)]];

    UILabel *t = [[UILabel alloc] initWithFrame:CGRectMake(pad, 16, iw, 26)];
    t.text = @"UE Dumper"; t.textColor = UIColor.whiteColor; t.font = [UIFont systemFontOfSize:22 weight:UIFontWeightBold]; [c addSubview:t];
    UILabel *s = [[UILabel alloc] initWithFrame:CGRectMake(pad, 43, iw, 16)];
    s.text = @"Unreal Engine 4.23+ / 5 · arm64"; s.textColor = [UIColor colorWithWhite:1 alpha:0.55]; s.font = [UIFont systemFontOfSize:12]; [c addSubview:s];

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

    self.log = [[UITextView alloc] initWithFrame:CGRectMake(pad - 4, 308, iw + 8, ph - 308 - 12)];
    self.log.backgroundColor = UIColor.clearColor; self.log.editable = NO; self.log.textColor = [UIColor colorWithWhite:1 alpha:0.85];
    self.log.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular]; self.log.text = @"Ready.\n"; [c addSubview:self.log];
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
        u.log.text = [u.log.text stringByAppendingFormat:@"%@\n", m];
        [u.log scrollRangeToVisible:NSMakeRange(u.log.text.length, 0)]; }); };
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
    u64 n = strtoull(self.fN.text.UTF8String, NULL, 16), o = strtoull(self.fO.text.UTF8String, NULL, 16);
    NSString *dir = self.dir;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        doDump(mode, n, o, dir);
        dispatch_async(dispatch_get_main_queue(), ^{ self.running = NO; });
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
