// dumper.mm — 极简版: 只用硬编码偏移读 GUObjectArray
// GUObjectArray = base + 0x6303330   (从运行时 __DATA 转储算出, 已交叉验证)
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <mach-o/dyld.h>
#import <mach/mach.h>
#include <string>
#include <vector>
#include <unordered_map>
#include <algorithm>

#define GUOBJ_OFF 0x6303330ULL
#define FNAME_KEY_OFF 0x62aeef0ULL

static uintptr_t g_base = 0;
static FILE* g_fp = NULL;
static NSString* g_path = nil;
static NSMutableString* g_out = nil;

static void L(NSString* fmt, ...) {
    va_list ap; va_start(ap, fmt);
    NSString* s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    if (g_fp) { fprintf(g_fp, "%s\n", s.UTF8String); fflush(g_fp); }
    if (g_out) { [g_out appendString:s]; [g_out appendString:@"\n"]; }
    NSLog(@"[UED] %@", s);
}

static inline bool sr(uintptr_t a, void* d, size_t n) {
    if (!a || a < 0x100000000ULL || (a >> 48) != 0) return false;
    vm_size_t got = 0;
    return vm_read_overwrite(mach_task_self(), (vm_address_t)a, (vm_size_t)n,
                             (vm_address_t)d, &got) == KERN_SUCCESS && got == (vm_size_t)n;
}
template <class T> static inline bool rd(uintptr_t a, T& v) { return sr(a, &v, sizeof(T)); }

static void runDump(void) {
    @autoreleasepool {
        g_base = (uintptr_t)_dyld_get_image_header(0);
        L(@"=== FIXED DUMP  base=%p ===", (void*)g_base);

        uintptr_t P = g_base + (uintptr_t)GUOBJ_OFF;
        uintptr_t objs = 0;
        uint32_t mx = 0, nm = 0, nc = 0;
        rd(P + 0x10, objs);
        rd(P + 0x20, mx);
        rd(P + 0x24, nm);
        rd(P + 0x2C, nc);
        L(@"GUObjectArray P=%p  ObjObjects=%p  Max=%u  Num=%u  Chunks=%u",
          (void*)P, (void*)objs, mx, nm, nc);

        if (!objs || nm < 1000 || nm > 4000000 || nc < 1 || nc > 0x40) {
            L(@"!! 结构校验失败, 试着看原始字节:");
            uint8_t raw[0x40] = {0};
            if (sr(P, raw, sizeof raw)) {
                for (int i = 0; i < 0x40; i += 16) {
                    NSMutableString* h = [NSMutableString string];
                    for (int j = 0; j < 16; j++) [h appendFormat:@"%02x ", raw[i + j]];
                    L(@"    +0x%02x  %@", i, h);
                }
            }
            return;
        }

        // ---- 枚举全部对象（不需要 GNames）----
        std::unordered_map<uintptr_t, int> hist;
        std::unordered_map<uintptr_t, uintptr_t> sample;
        int n = 0;
        const uint64_t stride = 0x18;

        L(@"---- OBJECTS ----");
        for (uint32_t i = 0; i < nm; i++) {
            uint32_t ci = i >> 16, ii = i & 0xFFFF;
            if ((int32_t)ci >= (int32_t)nc) break;
            uintptr_t chunk = 0;
            if (!rd(objs + (uintptr_t)ci * 8, chunk) || !chunk) continue;
            uintptr_t o = 0;
            if (!rd(chunk + (uintptr_t)ii * stride, o) || !o) continue;
            uint8_t b[0x28];
            if (!sr(o, b, sizeof b)) continue;
            uintptr_t cls = *(uintptr_t*)(b + 0x10);
            uint32_t  ni  = *(uint32_t*)(b + 0x18);
            int32_t   nn  = *(int32_t*)(b + 0x1C);
            uintptr_t out = *(uintptr_t*)(b + 0x20);
            n++;
            hist[cls]++;
            if (!sample.count(cls)) sample[cls] = o;
            if (n <= 2500)
                L(@"[%06u] %p  cls=%p  ni=0x%x  num=%d  outer=%p",
                  i, (void*)o, (void*)cls, ni, nn, (void*)out);
        }
        L(@"objects = %d, unique classes = %zu", n, (size_t)hist.size());

        std::vector<std::pair<uintptr_t,int>> v(hist.begin(), hist.end());
        std::sort(v.begin(), v.end(), [](auto& a, auto& b){ return a.second > b.second; });
        L(@"---- CLASS HISTOGRAM ----");
        for (size_t i = 0; i < v.size() && i < 120; i++)
            L(@"  cls=%p  count=%d  sample=%p",
              (void*)v[i].first, v[i].second, (void*)sample[v[i].first]);

        // ---- FName 的 XOR key（记录下来, 供下一步用）----
        uint64_t k1 = 0, k2 = 0;
        if (rd(g_base + FNAME_KEY_OFF, k1) && rd(g_base + FNAME_KEY_OFF + 8, k2))
            L(@"FName XOR keys: k1=0x%llx k2=0x%llx  K=0x%llx",
              (unsigned long long)k1, (unsigned long long)k2,
              (unsigned long long)(k1 ^ k2));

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

@interface UIViewController (UEDump)
- (void)shareDumpFile;
@end

@implementation UIViewController (UEDump)
- (void)shareDumpFile {
    UIActivityViewController* avc = [[UIActivityViewController alloc]
        initWithActivityItems:@[[NSURL fileURLWithPath:g_path]] applicationActivities:nil];
    [self presentViewController:avc animated:YES completion:nil];
}
@end

__attribute__((constructor))
static void entry(void) {
    @autoreleasepool {
        g_out = [NSMutableString new];
        NSString* doc = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory,
                                                            NSUserDomainMask, YES).firstObject;
        g_path = [doc stringByAppendingPathComponent:@"ue_dump.txt"];
        g_fp = fopen(g_path.UTF8String, "w");
        L(@"loaded -> %@", g_path);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(10 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            runDump();
            if (g_fp) { fclose(g_fp); g_fp = NULL; }
            NSString* head = [g_out length] > 30000 ? [g_out substringToIndex:30000] : g_out;
            showPanel(head);
        });
    }
}
