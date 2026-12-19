#import "common.h"

int g_ace_verbose = 0;

/* ------------------------------------------------------------------ *
 * 路径黑名单
 * 依据样本 __cstring 里出现的检测字符串整理：
 *   root_alert / symlinks / shadowed / black_module_macho /
 *   crack_scaner_objvm / scan_engine_objvm / Flex modifier
 * 这些项对应越狱环境、注入框架、Hook 工具的常规落点。
 * ------------------------------------------------------------------ */
static const char *kBannedPaths[] = {
    "/var/jb",
    "/private/preboot",
    "/Applications/Cydia.app",
    "/Applications/Sileo.app",
    "/Applications/Zebra.app",
    "/Applications/Installer.app",
    "/Library/MobileSubstrate",
    "/Library/TweakInject",
    "/Library/PreferenceBundles",
    "/Library/PreferenceLoader",
    "/usr/lib/libsubstrate",
    "/usr/lib/libhooker",
    "/usr/lib/TweakInject",
    "/usr/libexec/cydia",
    "/usr/libexec/sftp-server",
    "/usr/sbin/sshd",
    "/usr/bin/ssh",
    "/bin/bash",
    "/bin/sh",
    "/etc/apt",
    "/private/etc/apt",
    "/private/var/lib/dpkg",
    "/var/lib/dpkg",
    "/var/cache/apt",
    "/var/mobile/Library/Cydia",
    "/var/mobile/Library/Sileo",
    "/var/mobile/Library/Filza",
    "/var/mobile/Documents/Filza",
    "/var/checkra1n",
    "/var/binpack",
    "/var/jb/usr/lib",
    "/var/containers/Bundle/tweaksupport",
    "/Library/Frameworks/CydiaSubstrate.framework",
    "/Library/Frameworks/Ellepkg.framework",
    "/usr/lib/libellekit",
    "/usr/lib/libjailbreak",
    "/usr/lib/systemhook",
    "/var/mobile/Library/Preferences/com.julioverne.flex",
    "/var/mobile/Library/Preferences/com.julioverne.flex3",
    "/var/mobile/Library/Preferences/com.julioverne.flex4",
    "/var/mobile/Documents/Flex",
    NULL
};

static const char *kBannedImageSubstrings[] = {
    "acebypass",
    "ESP_codev",
    "ESP_ACE",
    "libdobby",
    "Dobby",
    "substrate",
    "Substrate",
    "ellekit",
    "ElleKit",
    "TweakInject",
    "cycript",
    "frida",
    "Frida",
    "Flex",
    "libFLEX",
    "Cephei",
    "PreferenceLoader",
    "libhooker",
    "jailbreakd",
    "libjailbreak",
    "systemhook",
    "rocketbootstrap",
    "AppSync",
    "BTstack",
    "ArssMenu",
    "KrythonZ",
    NULL
};

BOOL abd_banned_path(const char *path)
{
    if (!path) return NO;
    for (int i = 0; kBannedPaths[i]; i++) {
        if (strncmp(path, kBannedPaths[i], strlen(kBannedPaths[i])) == 0) return YES;
        if (strstr(path, kBannedPaths[i]) != NULL) return YES;
    }
    return NO;
}

BOOL abd_banned_image(const char *name)
{
    if (!name) return NO;
    for (int i = 0; kBannedImageSubstrings[i]; i++) {
        if (strcasestr(name, kBannedImageSubstrings[i]) != NULL) return YES;
    }
    return NO;
}

/* ------------------------------------------------------------------ *
 * 符号解析：ACE 的 SDK 常常是 dlopen 进来的独立 dylib，
 * 既可能出现在 RTLD_DEFAULT，也可能只能按镜像 handle 取。
 * ------------------------------------------------------------------ */
void *abd_dlsym(const char *name)
{
    if (!name) return NULL;

    void *p = dlsym(RTLD_DEFAULT, name);
    if (p) return p;

    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *img = _dyld_get_image_name(i);
        if (!img) continue;
        void *handle = dlopen(img, RTLD_LAZY | RTLD_NOLOAD);
        if (!handle) continue;
        void *sym = dlsym(handle, name);
        if (sym) {
            /* 不 dlclose，避免 SDK 生命周期被打断 */
            return sym;
        }
        dlclose(handle);
    }
    return NULL;
}

BOOL abd_addr_in_ace(void *addr)
{
    if (!addr) return NO;
    Dl_info info;
    if (dladdr(addr, &info) == 0 || !info.dli_fname) return NO;
    const char *n = info.dli_fname;
    if (strcasestr(n, "tersafe") || strcasestr(n, "TssSdk") || strcasestr(n, "tss_sdk") ||
        strcasestr(n, "ACE") || strcasestr(n, "ace_") || strcasestr(n, "tp2") ||
        strcasestr(n, "anti") || strcasestr(n, "anext")) {
        return YES;
    }
    return NO;
}

/* ------------------------------------------------------------------ *
 * ObjC swizzle
 * ------------------------------------------------------------------ */
IMP abd_swizzle(Class cls, SEL sel, IMP replacement, const char *tag)
{
    if (!cls || !sel || !replacement) return NULL;
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) {
        Method cm = class_getClassMethod(cls, sel);
        if (!cm) {
            ACE_LOG("swizzle miss: %s", tag ? tag : "?");
            return NULL;
        }
        m = cm;
    }
    IMP old = method_setImplementation(m, replacement);
    ACE_LOG("swizzle ok: %s", tag ? tag : "?");
    return old;
}