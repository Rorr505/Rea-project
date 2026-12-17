// acefix.m — ACE(tersafe) env-layer neutralizer (non-jb)
// GOT rebind on tersafe imports + ObjC swizzle. No __TEXT patches.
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
#include <stdarg.h>
#include "gotpatch.h"

// ---------------------------------------------------------------- switches
#define ACEFIX_FAKE_ATTEST       1
#define ACEFIX_FAKE_RECEIPT      1
#define ACEFIX_SUPPRESS_MSGBOX   1
#define ACEFIX_ALLOW_DEBUGGER    1
#define ACEFIX_HIDE_IMAGES       1

// must match Theos LIBRARY_NAME output
static const char *kSelfSuffix   = "RustMobile.dylib";
static const char *kAceImage     = "tersafe.framework/tersafe";

// status for UI (Tweak_UI_ESP.mm)
int g_ace_rebind_hits  = 0;
int g_ace_hooks_armed  = 0;
int g_ace_tersafe_seen = 0;

// ---------------------------------------------------------------- jail paths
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

// ---------------------------------------------------------------- originals
static int      (*orig_stat)(const char *, struct stat *);
static int      (*orig_lstat)(const char *, struct stat *);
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

// ---------------------------------------------------------------- fs hooks
static int fake_stat(const char *path, struct stat *buf)
{
    if (is_jail_path(path)) { errno = ENOENT; return -1; }
    return orig_stat ? orig_stat(path, buf) : -1;
}
static int fake_lstat(const char *path, struct stat *buf)
{
    if (is_jail_path(path)) { errno = ENOENT; return -1; }
    return orig_lstat ? orig_lstat(path, buf) : -1;
}
static int fake_access(const char *path, int mode)
{
    if (is_jail_path(path)) { errno = ENOENT; return -1; }
    return orig_access ? orig_access(path, mode) : -1;
}
static int fake_faccessat(int fd, const char *path, int mode, int flags)
{
    if (is_jail_path(path)) { errno = ENOENT; return -1; }
    return orig_faccessat ? orig_faccessat(fd, path, mode, flags) : -1;
}
static int fake_open(const char *path, int flags, ...)
{
    mode_t m = 0;
    if (flags & O_CREAT) {
        va_list ap; va_start(ap, flags);
        m = (mode_t)va_arg(ap, int);
        va_end(ap);
    }
    if (is_jail_path(path)) { errno = ENOENT; return -1; }
    return orig_open ? orig_open(path, flags, m) : -1;
}
static int fake_openat(int fd, const char *path, int flags, ...)
{
    mode_t m = 0;
    if (flags & O_CREAT) {
        va_list ap; va_start(ap, flags);
        m = (mode_t)va_arg(ap, int);
        va_end(ap);
    }
    if (is_jail_path(path)) { errno = ENOENT; return -1; }
    return orig_openat ? orig_openat(fd, path, flags, m) : -1;
}
static int fake_statfs(const char *path, struct statfs *buf)
{
    if (is_jail_path(path)) { errno = ENOENT; return -1; }
    return orig_statfs ? orig_statfs(path, buf) : -1;
}
static FILE *fake_fopen(const char *path, const char *mode)
{
    if (is_jail_path(path)) { errno = ENOENT; return NULL; }
    return orig_fopen ? orig_fopen(path, mode) : NULL;
}
static DIR *fake_opendir(const char *path)
{
    if (is_jail_path(path)) { errno = ENOENT; return NULL; }
    return orig_opendir ? orig_opendir(path) : NULL;
}
static char *fake_realpath(const char *path, char *resolved)
{
    if (is_jail_path(path)) { errno = ENOENT; return NULL; }
    return orig_realpath ? orig_realpath(path, resolved) : NULL;
}
static ssize_t fake_readlink(const char *path, char *buf, size_t len)
{
    if (is_jail_path(path)) { errno = ENOENT; return -1; }
    return orig_readlink ? orig_readlink(path, buf, len) : -1;
}

// ---------------------------------------------------------------- anti-debug / enum
static int fake_ptrace(int request, pid_t pid, caddr_t addr, int data)
{
#if ACEFIX_ALLOW_DEBUGGER
    if (request == 31 /* PT_DENY_ATTACH */) {
        NSLog(@"[acefix] blocked PT_DENY_ATTACH");
        return 0;
    }
#endif
    return orig_ptrace ? orig_ptrace(request, pid, addr, data) : 0;
}

static int fake_sysctl(int *name, u_int namelen, void *oldp, size_t *oldlenp,
                       void *newp, size_t newlen)
{
    if (namelen >= 1 && name[0] == CTL_KERN && namelen >= 2 &&
        (name[1] == KERN_PROC || name[1] == KERN_PROC_ALL || name[1] == KERN_PROC_PID)) {
        if (oldp && oldlenp) { *oldlenp = 0; }
        return 0;
    }
    return orig_sysctl ? orig_sysctl(name, namelen, oldp, oldlenp, newp, newlen) : -1;
}

static int fake_sysctlbyname(const char *name, void *oldp, size_t *oldlenp,
                             void *newp, size_t newlen)
{
    if (name && strncmp(name, "kern.proc", 9) == 0) {
        if (oldp && oldlenp) *oldlenp = 0;
        return 0;
    }
    if (name && (strcmp(name, "kern.secure_kernel") == 0 ||
                 strcmp(name, "security.mac.proc_enforce") == 0)) {
        int v = 1;
        if (oldp && oldlenp && *oldlenp >= sizeof(int)) {
            memcpy(oldp, &v, sizeof(v));
            *oldlenp = sizeof(v);
            return 0;
        }
        errno = ENOMEM;
        return -1;
    }
    return orig_sysctlbyname ? orig_sysctlbyname(name, oldp, oldlenp, newp, newlen) : -1;
}

static void *fake_dlopen(const char *path, int mode)
{
    static const char *bad[] = {
        "Substrate", "libhooker", "ellekit", "frida",
        "cycript", "libblackjack", "TweakInject", NULL
    };
    if (path) for (int i = 0; bad[i]; i++)
        if (strstr(path, bad[i])) {
            NSLog(@"[acefix] blocked dlopen %s", path);
            return NULL;
        }
    return orig_dlopen ? orig_dlopen(path, mode) : NULL;
}

#if ACEFIX_HIDE_IMAGES
static uint32_t (*orig_image_count)(void);
static const char *(*orig_image_name)(uint32_t);
static const struct mach_header *(*orig_image_header)(uint32_t);
static int g_self_index = -1;

static void locate_self(void)
{
    if (!orig_image_count || !orig_image_name) return;
    uint32_t n = orig_image_count();
    for (uint32_t i = 0; i < n; i++) {
        const char *p = orig_image_name(i);
        if (p && strstr(p, kSelfSuffix)) { g_self_index = (int)i; return; }
    }
}

static uint32_t fake_image_count(void)
{
    uint32_t n = orig_image_count ? orig_image_count() : 0;
    return (g_self_index >= 0 && n > 0) ? n - 1 : n;
}
static const char *fake_image_name(uint32_t idx)
{
    if (g_self_index >= 0 && (int)idx >= g_self_index) idx++;
    return orig_image_name ? orig_image_name(idx) : NULL;
}
static const struct mach_header *fake_image_header(uint32_t idx)
{
    if (g_self_index >= 0 && (int)idx >= g_self_index) idx++;
    return orig_image_header ? orig_image_header(idx) : NULL;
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
        return;
    }
#endif
    if (g_orig_presentVC)
        ((void (*)(id, SEL, UIViewController *, BOOL, id))g_orig_presentVC)(
            self, _cmd, vc, animated, completion);
}

#if ACEFIX_FAKE_ATTEST
static BOOL acefix_attest_supported(id self, SEL _cmd) { return NO; }
static id   acefix_attest_shared(id self, SEL _cmd)    { return nil; }
#endif

#if ACEFIX_FAKE_RECEIPT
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

// ---------------------------------------------------------------- helpers
static bool tersafe_loaded(void)
{
    uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        const char *p = _dyld_get_image_name(i);
        if (p && strstr(p, kAceImage)) return true;
    }
    return false;
}

static void install_objc_only(void)
{
#if ACEFIX_FAKE_ATTEST
    Class att = NSClassFromString(@"DCAppAttestService");
    if (att) {
        swz(object_getClass((id)att), @selector(isSupported), (IMP)acefix_attest_supported, NULL);
        swz(object_getClass((id)att), @selector(sharedService), (IMP)acefix_attest_shared, NULL);
    }
#endif
#if ACEFIX_FAKE_RECEIPT
    swz([NSBundle class], @selector(appStoreReceiptURL), (IMP)acefix_receipt_url, NULL);
#endif
    swz([UIScreen class], @selector(isCaptured), (IMP)acefix_is_captured, NULL);
    swz([UIViewController class], @selector(presentViewController:animated:completion:),
        (IMP)acefix_presentVC, &g_orig_presentVC);
}

// ---------------------------------------------------------------- install
static void install_hooks(void)
{
    static int once_ok = 0;
    if (once_ok) return;

    if (!tersafe_loaded()) {
        NSLog(@"[acefix] tersafe not ready, skip rebind");
        g_ace_hooks_armed = 1;   // constructor path reached
        install_objc_only();
        return;
    }

    acp_hook hooks[] = {
        { "stat",           (void *)fake_stat,        (void **)&orig_stat },
        { "lstat",          (void *)fake_lstat,       (void **)&orig_lstat },
        { "access",         (void *)fake_access,      (void **)&orig_access },
        { "faccessat",      (void *)fake_faccessat,   (void **)&orig_faccessat },
        { "open",           (void *)fake_open,        (void **)&orig_open },
        { "openat",         (void *)fake_openat,      (void **)&orig_openat },
        { "fopen",          (void *)fake_fopen,       (void **)&orig_fopen },
        { "opendir",        (void *)fake_opendir,     (void **)&orig_opendir },
        { "statfs",         (void *)fake_statfs,      (void **)&orig_statfs },
        { "realpath",       (void *)fake_realpath,    (void **)&orig_realpath },
        { "readlink",       (void *)fake_readlink,    (void **)&orig_readlink },
        { "ptrace",         (void *)fake_ptrace,      (void **)&orig_ptrace },
        { "sysctl",         (void *)fake_sysctl,      (void **)&orig_sysctl },
        { "sysctlbyname",   (void *)fake_sysctlbyname,(void **)&orig_sysctlbyname },
        { "dlopen",         (void *)fake_dlopen,      (void **)&orig_dlopen },
#if ACEFIX_HIDE_IMAGES
        { "_dyld_image_count",      (void *)fake_image_count,  (void **)&orig_image_count },
        { "_dyld_get_image_name",   (void *)fake_image_name,   (void **)&orig_image_name },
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
    if (hit > 0) locate_self();
#endif

    install_objc_only();

    if (hit > 0)
        once_ok = 1;
}

__attribute__((constructor(101)))
static void acefix_init(void)
{
    @autoreleasepool {
        // do NOT rebind here — previous crash was acp_rebind_image during dyld init
        NSLog(@"[acefix] armed (delayed 3s)");
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3ull * NSEC_PER_SEC),
                       dispatch_get_main_queue(), ^{
            install_hooks();
            // one more try if tersafe loaded later
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3ull * NSEC_PER_SEC),
                           dispatch_get_main_queue(), ^{
                install_hooks();
            });
        });
    }
}
