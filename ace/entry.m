#import "common.h"

/*
 * 加载顺序说明：
 *   1) constructor 里先装环境面 hook —— 这些不依赖 ACE 是否已加载，
 *      越早装越好，否则 SDK 的 init 期间做的探测会漏过去；
 *   2) 主线程装 UI 面 swizzle（UIKit 类需要已注册）；
 *   3) 后台轮询等待 ACE 模块被 dlopen，一旦符号可见立即挂上 ACE 面 hook。
 */

static void abd_bootstrap(void)
{
    abd_install_env_hooks();

    dispatch_async(dispatch_get_main_queue(), ^{
        abd_install_ui_hooks();
    });

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        for (int i = 0; i < 900; i++) {   /* 约 180 秒窗口 */
            void *p = abd_dlsym("_tss_sdk_init");
            if (!p) p = abd_dlsym("tss_unity_is_enable");
            if (!p) p = abd_dlsym("_tss_sdk_ischeatpacket");
            if (p) {
                abd_install_ace_hooks();
                ACE_LOG("ace module detected, hooks armed");
                return;
            }
            usleep(200 * 1000);
        }
        ACE_LOG("ace module not seen in window");
    });
}

__attribute__((constructor))
static void abd_entry(void)
{
    @autoreleasepool {
        abd_bootstrap();
        ACE_LOG("loaded v%s", ACE_BYPASS_VERSION);
    }
}