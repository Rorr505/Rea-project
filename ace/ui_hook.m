#import "common.h"

/*
 * UI 面 hook。
 * 样本里存在：
 *   AceUIAlertViewController / AceMsgBoxImp (ShowMessageBoxWithTitle:Message:LeftBtn:RightBtn:)
 *   ScreenShot / isCaptured / UIScreenCapturedDidChangeNotification / [ScreenShot]Abort
 *   "Your device has a Flex modifier installed. Please resume the game after uninstall the modifier."
 * 作用：把警告/封禁弹窗静默掉、把截屏与录屏状态翻成未采集，
 * 让客户端侧的检测反馈链路看不到任何“命中”证据。
 */

static IMP orig_present;
static IMP orig_show_msgbox;
static IMP orig_is_captured;
static IMP orig_window_is_captured;
static IMP orig_alert_view_show;

static const char *kBlockKeywords[] = {
    /* 英文（样本内置文案） */
    "Flex", "modifier", "cheat", "Cheat", "hack", "violat", "blocked", "Blocked",
    "suspend", "banned", "Ban", "abnormal", "Abnormal", "unauthorized", "third-party",
    "illegal", "detected", "Detection", "restart the game",
    /* 中文（国服/台服文案） */
    "外挂", "作弊", "违规", "封禁", "封停", "第三方", "修改器", "检测到",
    "异常", "环境", "退出游戏", "禁止", "处罚",
    NULL
};

static BOOL text_hits(NSString *text)
{
    if (!text || ![text isKindOfClass:[NSString class]] || text.length == 0) return NO;
    for (int i = 0; kBlockKeywords[i]; i++) {
        if ([text rangeOfString:[NSString stringWithUTF8String:kBlockKeywords[i]]
                        options:NSCaseInsensitiveSearch].location != NSNotFound)
            return YES;
    }
    return NO;
}

static BOOL controller_is_ace_popup(UIViewController *vc)
{
    if (!vc) return NO;
    NSString *cls = NSStringFromClass([vc class]);
    if ([cls containsString:@"Ace"] || [cls containsString:@"Tss"] ||
        [cls containsString:@"AntiCheat"] || [cls containsString:@"MsgBox"])
        return YES;
    if ([vc isKindOfClass:[UIAlertController class]] || [vc isKindOfClass:[UIAlertView class]]) {
        NSString *title = nil, *message = nil;
        @try {
            if ([vc respondsToSelector:NSSelectorFromString(@"title")])
                title = [vc valueForKey:@"title"];
            if ([vc respondsToSelector:NSSelectorFromString(@"message")])
                message = [vc valueForKey:@"message"];
        } @catch (__unused NSException *e) {}
        if (text_hits(title) || text_hits(message)) return YES;
    }
    return NO;
}

static void my_present(UIViewController *self, SEL _cmd, UIViewController *vc,
                       BOOL animated, void (^completion)(void))
{
    if (controller_is_ace_popup(vc)) {
        ACE_LOG("popup suppressed: %s", NSStringFromClass([vc class]).UTF8String);
        if (completion) completion();
        return;
    }
    ((void (*)(id, SEL, UIViewController *, BOOL, void (^)(void)))orig_present)
        (self, _cmd, vc, animated, completion);
}

static void my_show_msgbox(id self, SEL _cmd, NSString *title, NSString *msg,
                           NSString *left, NSString *right)
{
    if (text_hits(title) || text_hits(msg)) {
        ACE_LOG("msgbox suppressed: %s", msg ? msg.UTF8String : "");
        return;
    }
    ((void (*)(id, SEL, NSString *, NSString *, NSString *, NSString *))orig_show_msgbox)
        (self, _cmd, title, msg, left, right);
}

static void my_alertview_show(id self, SEL _cmd)
{
    NSString *title = nil, *message = nil;
    @try {
        title = [self valueForKey:@"title"];
        message = [self valueForKey:@"message"];
    } @catch (__unused NSException *e) {}
    if (text_hits(title) || text_hits(message)) {
        ACE_LOG("alertview suppressed");
        return;
    }
    ((void (*)(id, SEL))orig_alert_view_show)(self, _cmd);
}

static BOOL my_is_captured(id self, SEL _cmd)
{
    return NO;
}

void abd_install_ui_hooks(void)
{
    static int done = 0;
    if (done) return;
    done = 1;

    orig_present = abd_swizzle([UIViewController class],
                               @selector(presentViewController:animated:completion:),
                               (IMP)my_present, "presentViewController");
    orig_is_captured = abd_swizzle([UIScreen class], @selector(isCaptured), (IMP)my_is_captured, "UIScreen.isCaptured");

    if (@available(iOS 15.0, *)) {
        orig_window_is_captured = abd_swizzle([UIWindow class], @selector(isCaptured), (IMP)my_is_captured, "UIWindow.isCaptured");
    }

    Class ace_vc = NSClassFromString(@"AceUIAlertViewController");
    if (ace_vc) {
        Class parent = class_getSuperclass(ace_vc);
        /* 父类很可能就是 UIViewController —— 已经被换过，重复 swizzle 会拿到自己的 IMP 造成递归 */
        if (parent && parent != [UIViewController class]) {
            IMP p = abd_swizzle(parent, @selector(presentViewController:animated:completion:),
                                (IMP)my_present, "AceUIAlertViewController.super.present");
            if (p && p != (IMP)my_present) orig_present = p;
        }
    }

    Class msgbox = NSClassFromString(@"AceMsgBoxImp");
    if (msgbox) {
        orig_show_msgbox = abd_swizzle(msgbox,
            @selector(ShowMessageBoxWithTitle:Message:LeftBtn:RightBtn:),
            (IMP)my_show_msgbox, "AceMsgBoxImp.ShowMessageBox");
        orig_alert_view_show = abd_swizzle(msgbox, @selector(show), (IMP)my_alertview_show, "AceMsgBoxImp.show");
    }

    Class screen_shot = NSClassFromString(@"ScreenShot");
    if (screen_shot) {
        abd_swizzle(screen_shot, NSSelectorFromString(@"isCaptured"), (IMP)my_is_captured, "ScreenShot.isCaptured");
    }

    /* 录屏/截屏状态变化通知直接吞掉 */
    [[NSNotificationCenter defaultCenter] addObserverForName:@"UIScreenCapturedDidChangeNotification"
                                                      object:nil queue:nil
                                                  usingBlock:^(__unused NSNotification *n) {
        ACE_LOG("screen captured notification swallowed");
    }];

    ACE_LOG("ui hooks installed");
}