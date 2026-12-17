// acefix.m — ACE(tersafe) 非越狱侧“环境层”中和器
//
// 设计原则（为什么这样做）：
//   * tersafe 的 __TEXT 有自校验痕迹（字符串 vm_main.img / "crc:%08x"）与
//     inline-hook 扫描（ms_set_inlie_hook / inline_hook_opcode_dismatch），
//     所以**不要**直接改它的机器码。本 dylib 只做两件事：
//       1) 改写 tersafe 的 import 指针槽（数据段）——不产生任何 opcode 变化；
//       2) swizzle Objective-C 方法——只改 method list，不改代码。
//   * 本 dylib 自身放在 .app/Frameworks/ 下、名字平平无奇，
//     在 dyld 镜像列表里看起来就像游戏自带的一个 SDK 框架。
//
// 编译：theos（见 Makefile）或
//   xcrun -sdk iphoneos clang -arch arm64e -arch arm64 -dynamiclib -fobjc-arc \
//     -framework Foundation -framework UIKit -framework DeviceCheck \
//     -install_name @rpath/libACECfg.dylib *.m *.c -o libACECfg.dylib
//
// 加载：把 LC_LOAD_DYLIB @rpath/libACECfg.dylib 注入**游戏主二进制**，
//      不要注入 tersafe（注入 tersafe 会让它的自校验哈希变化）。
#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <objc/message.h>
#include <mach-o/dyld.h>
#include <dlfcn.h>
#include <sys/sysctl.h>
#include <sys/stat.h>
#include <sys/mount.h>
#include <fcntl.h>
#include <unistd.h>
#include <dirent.h>
#include <errno.h>
#include <string.h>
#include <stdio.h>
#include "gotpatch.h"
int g_ace_rebind_hits  = 0;
int g_ace_hooks_armed  = 0;
int g_ace_tersafe_seen = 0;

// ---------------------------------------------------------------- 开关
#define ACEFIX_FAKE_ATTEST       1   // 让 DCAppAttestService 表现为"本机不支持"
#define ACEFIX_FAKE_RECEIPT      1   // 伪造 App Store 收据路径返回值
#define ACEFIX_SUPPRESS_MSGBOX   1   // 吞掉 ACE 的风险弹窗与 exit()
#define ACEFIX_ALLOW_DEBUGGER    1   // 忽略 ptrace(PT_DENY_ATTACH)
#define ACEFIX_HIDE_IMAGES       1   // 在 dyld 镜像列表里隐藏本 dylib

static const char *kSelfSuffix   = "RustMobile.dylib";
static const char *kAceImage     = "tersafe.framework/tersafe";

// ---------------------------------------------------------------- 越狱指纹
static const char *kJailPaths[] = {
    "/Applications/Cydia.app", "/Applications/Sileo.app", "/Applications/Zebra.app",
    "/Library/MobileSubstrate", "/Library/MobileSubstrate/MobileSubstrate.dylib",
    "/usr/lib/libsubstrate.dylib", "/usr/lib/libhooker.dylib", "/usr/lib/libellekit.dylib",
    "/usr/sbin/sshd", "/usr/bin/ssh", "/bin/bash", "/bin/sh", "/usr/bin/apt",
    "/etc/apt", "/etc/dpkg", "/var/lib/dpkg", "/var/jb", "/private/var/jb",
    "/var/jb/usr/lib", "/usr/libexec/cydia", "/usr/bin/cycript", "/usr/lib/libcycript.dylib",
    "/.installed_unc0ver", "/.installed_dopamine", "/.installed_palera1n",
    "/var/containers/Bundle/tweaksupport", "/var/containers/Bundle/iosbinpack64",
    "/usr/libexec/frida-server", "/var/tmp/frida", "/usr/sbin/frida-server",
    NULL
};

static int is_jail_path(const char *p)
{
    if (!p) return 0;
    for (int i = 0; kJailPaths[i]; i++)
        if (strncmp(p, kJailPaths[i], strlen(kJailPaths[i])) == 0) return 1;
    if (strstr(p, "/var/jb/") || strstr(p, "MobileSubstrate")) return 1;
    return 0;
}

// ---------------------------------------------------------------- 原函数指针
static int      (*orig_stat)(const char *, struct stat *);
static int      (*orig_lstat)(const char *, struct stat *);
static int      (*orig_stat64)(const char *, struct stat64 *);
static int      (*orig_lstat64)(const char *, struct stat64 *);
static int      (*orig_access)(const char *, int);
static int      (*orig_faccessat)(int, const char *, int, int);
static int      (*orig_open)(const char *, int, ...);
static int      (*orig_statfs)(const char *, struct statfs *);
static int      (*orig_openat)(int, const char *, int, ...);
static FILE    *(*orig_fopen)(const char *, const char *);
static DIR     *(*orig_opendir)(const char *);
static char    *(*orig_realpath)(const char *, char *);
static ssize_t  (*orig_readlink)(const char *, char *, size_t);
static int      (*orig_ptrace)(int, pid_t, caddr_t, int);
static int      (*orig_sysctl)(int *, u_int, void *, size_t *, void *, size_t);
static int      (*orig_sysctlbyname)(const char *, void *, size_t *, void *, size_t);
static void    *(*orig_dlopen)(const char *, int);

// ---------------------------------------------------------------- 文件系统钩子
static int fake_stat(const char *path, struct stat *buf)
{
    if (is_jail_path(path)) { errno = ENOENT; return -1; }
    return orig_stat(path, buf);
}
static int fake_lstat(const char *path, struct stat *buf)
{
    if (is_jail_path(path)) { errno = ENOENT; return -1; }
    return orig_lstat(path, buf);
}
static int fake_stat64(const char *path, struct stat64 *buf)
{
    if (is_jail_path(path)) { errno = ENOENT; return -1; }
    return orig_stat64(path, buf);
}
static int fake_lstat64(const char *path, struct stat64 *buf)
{
    if (is_jail_path(path)) { errno = ENOENT; return -1; }
    return orig_lstat64(path, buf);
}
static int fake_access(const char *path, int mode)
{
    if (is_jail_path(path)) { errno = ENOENT; return -1; }
    return orig_access(path, mode);
}
static int fake_faccessat(int fd, const char *path, int mode, int flags)
{
    if (is_jail_path(path)) { errno = ENOENT; return -1; }
    return orig_faccessat(fd, path, mode, flags);
}
static int fake_open(const char *path, int flags, ...)
{
    mode_t m = 0;
    if (flags & O_CREAT) { va_list ap; va_start(ap, flags); m = va_arg(ap, mode_t); va_end(ap); }
    if (is_jail_path(path)) { errno = ENOENT; return -1; }
    return orig_open(path, flags, m);
}
static int fake_openat(int fd, const char *path, int flags, ...)
{
    mode_t m = 0;
    if (flags & O_CREAT) { va_list ap; va_start(ap, flags); m = va_arg(ap, mode_t); va_end(ap); }
    if (is_jail_path(path)) { errno = ENOENT; return -1; }
    return orig_openat(fd, path, flags, m);
}
static int fake_statfs(const char *path, struct statfs *buf)
{
    if (is_jail_path(path)) { errno = ENOENT; return -1; }
    return orig_statfs(path, buf);
}
static FILE *fake_fopen(const char *path, const char *mode)
{
    if (is_jail_path(path)) { errno = ENOENT; return NULL; }
    return orig_fopen(path, mode);
}
static DIR *fake_opendir(const char *path)
{
    if (is_jail_path(path)) { errno = ENOENT; return NULL; }
    return orig_opendir(path);
}
static char *fake_realpath(const char *path, char *resolved)
{
    if (is_jail_path(path)) { errno = ENOENT; return NULL; }
    return orig_realpath(path, resolved);
}
static ssize_t fake_readlink(const char *path, char *buf, size_t len)
{
    if (is_jail_path(path)) { errno = ENOENT; return -1; }
    return orig_readlink(path, buf, len);
}

// ---------------------------------------------------------------- 反调试 / 进程枚举
static int fake_ptrace(int request, pid_t pid, caddr_t addr, int data)
{
#if ACEFIX_ALLOW_DEBUGGER
    if (request == 31 /* PT_DENY_ATTACH */) {
        NSLog(@"[acefix] blocked PT_DENY_ATTACH");
        return 0;
    }
#endif
    return orig_ptrace(request, pid, addr, data);
}

static int fake_sysctl(int *name, u_int namelen, void *oldp, size_t *oldlenp,
                       void *newp, size_t newlen)
{
    // ACE 用 kern.proc.* 枚举进程找 frida-server / debugserver
    if (namelen >= 1 && name[0] == CTL_KERN && namelen >= 2 &&
        (name[1] == KERN_PROC || name[1] == KERN_PROC_ALL || name[1] == KERN_PROC_PID)) {
        if (oldp && oldlenp) { *oldlenp = 0; }
        return 0;
    }
    return orig_sysctl(name, namelen, oldp, oldlenp, newp, newlen);
}

static int fake_sysctlbyname(const char *name, void *oldp, size_t *oldlenp,
                             void *newp, size_t newlen)
{
    if (name && strncmp(name, "kern.proc", 9) == 0) {
        if (oldp && oldlenp) *oldlenp = 0;
        return 0;
    }
    // 常见越狱指纹 sysctl
    if (name && (strcmp(name, "kern.secure_kernel") == 0 ||
                 strcmp(name, "security.mac.proc_enforce") == 0)) {
        int v = 1;
        if (oldp && oldlenp && *oldlenp >= sizeof(int)) { memcpy(oldp, &v, sizeof(v)); *oldlenp = sizeof(v); return 0; }
        errno = ENOMEM; return -1;
    }
    return orig_sysctlbyname(name, oldp, oldlenp, newp, newlen);
}

static void *fake_dlopen(const char *path, int mode)
{
    static const char *bad[] = { "Substrate", "libhooker", "ellekit", "frida",
                                 "cycript", "libblackjack", "TweakInject", NULL };
    if (path) for (int i = 0; bad[i]; i++)
        if (strstr(path, bad[i])) { NSLog(@"[acefix] blocked dlopen %s", path); return NULL; }
    return orig_dlopen(path, mode);
}

#if ACEFIX_HIDE_IMAGES
// ------------------------------------------------- dyld 镜像列表隐身
static uint32_t (*orig_image_count)(void);
static const char *(*orig_image_name)(uint32_t);
static const struct mach_header *(*orig_image_header)(uint32_t);
static int g_self_index = -1;

static void locate_self(void)
{
    uint32_t n = orig_image_count();
    for (uint32_t i = 0; i < n; i++) {
        const char *p = orig_image_name(i);
        if (p && strstr(p, kSelfSuffix)) { g_self_index = (int)i; return; }
    }
}

static uint32_t fake_image_count(void)
{
    uint32_t n = orig_image_count();
    return (g_self_index >= 0 && n > 0) ? n - 1 : n;
}
static const char *fake_image_name(uint32_t idx)
{
    if (g_self_index >= 0 && (int)idx >= g_self_index) idx++;
    return orig_image_name(idx);
}
static const struct mach_header *fake_image_header(uint32_t idx)
{
    if (g_self_index >= 0 && (int)idx >= g_self_index) idx++;
    return orig_image_header(idx);
}
#endif

// ---------------------------------------------------------------- ObjC swizzle
static void swz(Class cls, SEL sel, IMP newImp, IMP *oldImp)
{
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) m = class_getClassMethod(cls, sel);
    if (!m) return;
    if (oldImp) *oldImp = method_getImplementation(m);
    method_setImplementation(m, newImp);
}

static IMP g_orig_presentVC = NULL;
static void acefix_presentVC(id self, SEL _cmd, UIViewController *vc,
                             BOOL animated, id completion)
{
#if ACEFIX_SUPPRESS_MSGBOX
    NSString *cn = NSStringFromClass([vc class]);
    if ([cn hasPrefix:@"Ace"] || [cn hasPrefix:@"Tss"] || [cn containsString:@"AceMsgBox"]) {
        NSLog(@"[acefix] suppressed ACE alert: %@", cn);
        return;   // 不弹窗 = 不 exit
    }
#endif
    ((void (*)(id, SEL, UIViewController *, BOOL, id))g_orig_presentVC)(self, _cmd, vc, animated, completion);
}

#if ACEFIX_FAKE_ATTEST
static BOOL acefix_attest_supported(id self, SEL _cmd) { return NO; }
static id   acefix_attest_shared(id self, SEL _cmd)    { return nil; }
#endif

#if ACEFIX_FAKE_RECEIPT
// 没有真 Apple 收据时，至少让路径存在且可读，避免走"缺失收据"硬分支
static NSURL *acefix_receipt_url(id self, SEL _cmd)
{
    NSString *p = [[[NSBundle mainBundle] bundlePath]
                   stringByAppendingPathComponent:@"_MASReceipt/receipt"];
    if ([[NSFileManager defaultManager] fileExistsAtPath:p])
        return [NSURL fileURLWithPath:p];
    return nil;
}
#endif

static BOOL acefix_is_captured(id self, SEL _cmd) { return NO; }

// ---------------------------------------------------------------- 安装
static void install_hooks(void)
{
    acp_hook hooks[] = {
        { "stat",           (void *)fake_stat,        (void **)&orig_stat },
        { "lstat",          (void *)fake_lstat,       (void **)&orig_lstat },
        { "stat64",         (void *)fake_stat64,      (void **)&orig_stat64 },
        { "lstat64",        (void *)fake_lstat64,     (void **)&orig_lstat64 },
        { "access",         (void *)fake_access,      (void **)&orig_access },
        { "faccessat",      (void *)fake_faccessat,   (void **)&orig_faccessat },
        { "open",           (void *)fake_open,        (void **)&orig_open },
        { "openat",         (void *)fake_openat,      (void **)&orig_openat },
        { "fopen",          (void *)fake_fopen,       (void **)&orig_fopen },
        { "opendir",        (void *)fake_opendir,     (void **)&orig_opendir },
        { "statfs",         (void *)fake_statfs,      (void **)&orig_statfs },
        { "realpath",       (void *)fake_realpath,    (void **)&orig_realpath },
        { "readlink",       (void *)fake_readlink,    (void **)&orig_readlink },
        // tersafe 不导入 ptrace（ACE 的 debugger 检测走 sysctl）；保留仅为对抗其它模块
        { "ptrace",         (void *)fake_ptrace,      (void **)&orig_ptrace },
        { "sysctl",         (void *)fake_sysctl,      (void **)&orig_sysctl },
        { "sysctlbyname",   (void *)fake_sysctlbyname,(void **)&orig_sysctlbyname },
        { "dlopen",         (void *)fake_dlopen,      (void **)&orig_dlopen },
#if ACEFIX_HIDE_IMAGES
        { "_dyld_image_count",  (void *)fake_image_count,  (void **)&orig_image_count },
        { "_dyld_get_image_name", (void *)fake_image_name, (void **)&orig_image_name },
        { "_dyld_get_image_header", (void *)fake_image_header, (void **)&orig_image_header },
#endif
    };
    int hit = acp_rebind_image(kAceImage, hooks, sizeof(hooks) / sizeof(hooks[0]));
g_ace_rebind_hits  = hit;
if (hit > 0)
    g_ace_tersafe_seen = 1;
g_ace_hooks_armed  = 1;
NSLog(@"[acefix] rebind tersafe imports: %d (0 = not loaded yet)", hit);

#if ACEFIX_HIDE_IMAGES
    if (hit >= 0) locate_self();
#endif

#if ACEFIX_FAKE_ATTEST
    Class att = NSClassFromString(@"DCAppAttestService");
    if (att) {
        swz(object_getClass((id)att), @selector(isSupported), (IMP)acefix_attest_supported, NULL);
        swz(object_getClass((id)att), @selector(sharedService), (IMP)acefix_attest_shared, NULL);
    }
#endif
#if ACEFIX_FAKE_RECEIPT
    if (hit >= 0)
        swz([NSBundle class], @selector(appStoreReceiptURL), (IMP)acefix_receipt_url, NULL);
#endif
    swz([UIScreen class], @selector(isCaptured), (IMP)acefix_is_captured, NULL);
    swz([UIViewController class], @selector(presentViewController:animated:completion:),
        (IMP)acefix_presentVC, &g_orig_presentVC);
}

__attribute__((constructor(101)))
static void acefix_init(void)
{
    @autoreleasepool {
        // libc/系统符号先取原地址（此时 ACE 可能还没加载，rebind 会返回 0，
        // 交给下面的轮询再补一次）
        install_hooks();
        if (!orig_stat) {  // 隐私模式下 dlsym 兜底
            orig_stat  = (void *)dlsym(RTLD_DEFAULT, "stat");
            orig_lstat = (void *)dlsym(RTLD_DEFAULT, "lstat");
        }
        // ACE 通常在游戏调用 TssSDKInit 时才加载/初始化；
        // 延迟 2 秒再补一遍 GOT 重绑，覆盖"后加载"的情况
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2ull * NSEC_PER_SEC),
                       dispatch_get_main_queue(), ^{ install_hooks(); });
        NSLog(@"[acefix] armed");
    }
}
