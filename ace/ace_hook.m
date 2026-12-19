#import "common.h"

/*
 * ACE (Anti-Cheat Expert / TssSdk) 导出符号接管。
 *
 * 样本导出表（arm64, stripped）中真实存在的入口：
 *   _tss_sdk_init / _tss_sdk_ioctl / _tss_sdk_ischeatpacket
 *   _tss_sdk_encryptpacket / _tss_sdk_decryptpacket / _tss_sdk_rcv_anti_data
 *   _tss_sdk_setgamestatus / _tss_sdk_setuserinfo / _tss_sdk_setuserinfo_ex
 *   _tss_sdk_setuserinfo_with_license / _tss_sdk_set_token / _tss_sdk_wait_verify
 *   _tss_sdk_gen_session_data / _tss_sdk_dec_tss_info / _tss_sdk_regist_tss_info_receiver
 *   tss_unity_is_enable / tss_unity_str
 *
 * 策略：全部保持原语义透传（避免服务端看到异常时序导致风控加分），
 * 只对“是否外挂包”的判定入口强制返回干净结果，
 * 并给 Unity 侧一个未启用 ACE 的表象。
 */

/* 8 参数万能签名，arm64 下前 8 个整型参数在 x0-x7，透传安全 */
typedef uint64_t (*abd_generic_fn)(uint64_t, uint64_t, uint64_t, uint64_t,
                                   uint64_t, uint64_t, uint64_t, uint64_t);

static abd_generic_fn orig_ischeatpacket;
static abd_generic_fn orig_init;
static abd_generic_fn orig_ioctl;
static abd_generic_fn orig_encryptpacket;
static abd_generic_fn orig_decryptpacket;
static abd_generic_fn orig_rcv_anti_data;
static abd_generic_fn orig_setgamestatus;
static abd_generic_fn orig_setuserinfo;
static abd_generic_fn orig_setuserinfo_ex;
static abd_generic_fn orig_setuserinfo_license;
static abd_generic_fn orig_set_token;
static abd_generic_fn orig_wait_verify;
static abd_generic_fn orig_gen_session_data;
static abd_generic_fn orig_dec_tss_info;
static abd_generic_fn orig_regist_receiver;
static abd_generic_fn orig_unity_is_enable;

static int g_ace_hooked = 0;
static int64_t g_ace_init_ret = -1;

/* 是否把 Unity 侧“ACE 已启用”翻成未启用：1 = 翻，0 = 保留原值 */
static int g_kill_unity_enable = 1;

static uint64_t my_ischeatpacket(uint64_t a, uint64_t b, uint64_t c, uint64_t d,
                                 uint64_t e, uint64_t f, uint64_t g, uint64_t h)
{
    (void)a; (void)b; (void)c; (void)d; (void)e; (void)f; (void)g; (void)h;
    ACE_LOG("ischeatpacket -> 0");
    return 0;   /* 一律判定为“不是外挂包” */
}

static uint64_t my_init(uint64_t a, uint64_t b, uint64_t c, uint64_t d,
                        uint64_t e, uint64_t f, uint64_t g, uint64_t h)
{
    uint64_t r = orig_init ? orig_init(a, b, c, d, e, f, g, h) : 0;
    g_ace_init_ret = (int64_t)r;
    ACE_LOG("init ret=0x%llx", (unsigned long long)r);
    return r;
}

static uint64_t my_ioctl(uint64_t a, uint64_t b, uint64_t c, uint64_t d,
                         uint64_t e, uint64_t f, uint64_t g, uint64_t h)
{
    uint64_t r = orig_ioctl ? orig_ioctl(a, b, c, d, e, f, g, h) : 0;
    ACE_LOG("ioctl(%llu) ret=0x%llx", (unsigned long long)a, (unsigned long long)r);
    return r;
}

static uint64_t my_encryptpacket(uint64_t a, uint64_t b, uint64_t c, uint64_t d,
                                 uint64_t e, uint64_t f, uint64_t g, uint64_t h)
{
    return orig_encryptpacket ? orig_encryptpacket(a, b, c, d, e, f, g, h) : 0;
}

static uint64_t my_decryptpacket(uint64_t a, uint64_t b, uint64_t c, uint64_t d,
                                 uint64_t e, uint64_t f, uint64_t g, uint64_t h)
{
    return orig_decryptpacket ? orig_decryptpacket(a, b, c, d, e, f, g, h) : 0;
}

static uint64_t my_rcv_anti_data(uint64_t a, uint64_t b, uint64_t c, uint64_t d,
                                 uint64_t e, uint64_t f, uint64_t g, uint64_t h)
{
    return orig_rcv_anti_data ? orig_rcv_anti_data(a, b, c, d, e, f, g, h) : 0;
}

static uint64_t my_unity_is_enable(uint64_t a, uint64_t b, uint64_t c, uint64_t d,
                                   uint64_t e, uint64_t f, uint64_t g, uint64_t h)
{
    uint64_t r = orig_unity_is_enable ? orig_unity_is_enable(a, b, c, d, e, f, g, h) : 0;
    if (g_kill_unity_enable) {
        ACE_LOG("tss_unity_is_enable(%llu) -> 0", (unsigned long long)r);
        return 0;
    }
    return r;
}

#define PASS(name)                                                                    \
    static uint64_t my_##name(uint64_t a, uint64_t b, uint64_t c, uint64_t d,         \
                              uint64_t e, uint64_t f, uint64_t g, uint64_t h)         \
    {                                                                                 \
        return orig_##name ? orig_##name(a, b, c, d, e, f, g, h) : 0;                 \
    }

PASS(setgamestatus)
PASS(setuserinfo)
PASS(setuserinfo_ex)
PASS(setuserinfo_license)
PASS(set_token)
PASS(wait_verify)
PASS(gen_session_data)
PASS(dec_tss_info)
PASS(regist_receiver)

#define HOOKSYM(sym, impl, orig)                                                        \
    do {                                                                                \
        void *p = abd_dlsym(sym);                                                       \
        if (!p) { ACE_LOG("missing %s", sym); break; }                                   \
        if (DobbyHook(p, (void *)(impl), (void **)&(orig)) != 0)                          \
            ACE_LOG("hook fail %s", sym);                                               \
        else                                                                            \
            ACE_LOG("hooked %s @ %p", sym, p);                                          \
    } while (0)

void abd_install_ace_hooks(void)
{
    if (g_ace_hooked) return;
    /* 先把环境面装好，ACE 一初始化就会开始探测 */
    abd_install_env_hooks();

    HOOKSYM("_tss_sdk_ischeatpacket", my_ischeatpacket, orig_ischeatpacket);
    HOOKSYM("_tss_sdk_init", my_init, orig_init);
    HOOKSYM("_tss_sdk_ioctl", my_ioctl, orig_ioctl);
    HOOKSYM("_tss_sdk_encryptpacket", my_encryptpacket, orig_encryptpacket);
    HOOKSYM("_tss_sdk_decryptpacket", my_decryptpacket, orig_decryptpacket);
    HOOKSYM("_tss_sdk_rcv_anti_data", my_rcv_anti_data, orig_rcv_anti_data);
    HOOKSYM("_tss_sdk_setgamestatus", my_setgamestatus, orig_setgamestatus);
    HOOKSYM("_tss_sdk_setuserinfo", my_setuserinfo, orig_setuserinfo);
    HOOKSYM("_tss_sdk_setuserinfo_ex", my_setuserinfo_ex, orig_setuserinfo_ex);
    HOOKSYM("_tss_sdk_setuserinfo_with_license", my_setuserinfo_license, orig_setuserinfo_license);
    HOOKSYM("_tss_sdk_set_token", my_set_token, orig_set_token);
    HOOKSYM("_tss_sdk_wait_verify", my_wait_verify, orig_wait_verify);
    HOOKSYM("_tss_sdk_gen_session_data", my_gen_session_data, orig_gen_session_data);
    HOOKSYM("_tss_sdk_dec_tss_info", my_dec_tss_info, orig_dec_tss_info);
    HOOKSYM("_tss_sdk_regist_tss_info_receiver", my_regist_receiver, orig_regist_receiver);
    HOOKSYM("tss_unity_is_enable", my_unity_is_enable, orig_unity_is_enable);

    g_ace_hooked = 1;
    ACE_LOG("ace hooks installed");
}