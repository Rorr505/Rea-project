// TSSBypass.m — ซ่อน jailbreak / debugger / dylib จาก Tencent ACE (TSS)
// + real status counters สำหรับ UI

#import <Foundation/Foundation.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <sys/proc.h>
#import <dlfcn.h>
#import <dirent.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <pthread.h>
#import <string.h>
#import <stdio.h>
#import <errno.h>
#import <unistd.h>
#import <fcntl.h>
#import <stdarg.h>
#include "fishhook.h"

// ============================================================
//  สถานะให้ UI อ่าน (real counters)
// ============================================================
bool g_bypassReady       = false;
int  g_bypassHookCount   = 0;
int  g_blockedPathCount  = 0;   // บล็อก path jailbreak กี่ครั้ง
int  g_hiddenImageCount  = 0;   // ซ่อน dylib กี่ครั้ง
int  g_sysctlBlockCount  = 0;   // บล็อก sysctl debugger กี่ครั้ง
bool g_aceIsCheatHooked  = false;

#pragma mark - path / image lists

static const char *kHiddenPaths[] = {
    "/Applications/Cydia.app",
    "/Applications/limera1n.app",
    "/Applications/greenpois0n.app",
    "/Applications/blackra1n.app",
    "/Applications/blacksn0w.app",
    "/Applications/redsn0w.app",
    "/Applications/Absinthe.app",
    "/Library/MobileSubstrate",
    "/usr/sbin/sshd",
    "/usr/bin/ssh",
    "/var/jb",
    "/usr/lib/libhooker",
    "/usr/lib/substitute",
    "/usr/lib/substrate",
    "/usr/lib/libellekit",
    "/usr/lib/TweakInject",
    "/etc/apt",
    "/var/lib/apt",
    "/var/lib/dpkg",
    "/.installed_unc0ver",
    "/.bootstrapped",
    "/System/Library/Caches/com.apple.factorydata",
    "/usr/lib/frida",
    "/usr/local/bin/frida",
    "frida-agent",
    "FridaGadget",
    "cycript",
    "substrate",
    "Substitute",
    "libhooker",
    "Dopamine",
    NULL
};

static BOOL path_hidden(const char *p) {
    if (!p) return NO;
    for (int i = 0; kHiddenPaths[i]; i++)
        if (strcasestr(p, kHiddenPaths[i])) return YES;
    return NO;
}

static BOOL image_hidden(const char *n) {
    if (!n) return NO;
    static const char *bad[] = {
        "TSSBypass", "Frida", "frida", "CydiaSubstrate", "Substrate", "Substitute",
        "libhooker", "ElleKit", "ellekit", "TweakInject", "cycript", "Dopamine",
        "Cheat", "cheat", "Hack", "flex", "Flex", "Tweak",
        "RustMobile",
        NULL
    };
    for (int i = 0; bad[i]; i++)
        if (strcasestr(n, bad[i])) return YES;
    return NO;
}

#pragma mark - 1) file / path hooks

static int (*o_stat)(const char *, struct stat *);
static int (*o_lstat)(const char *, struct stat *);
static int (*o_access)(const char *, int);
static int (*o_open)(const char *, int, ...);
static int (*o_openat)(int, const char *, int, ...);
static FILE *(*o_fopen_p)(const char *, const char *);
static DIR *(*o_opendir)(const char *);
static ssize_t (*o_readlink)(const char *, char *, size_t);

static int h_stat(const char *p, struct stat *b) {
    if (path_hidden(p)) { g_blockedPathCount++; errno = ENOENT; return -1; }
    return o_stat(p, b);
}
static int h_lstat(const char *p, struct stat *b) {
    if (path_hidden(p)) { g_blockedPathCount++; errno = ENOENT; return -1; }
    return o_lstat(p, b);
}
static int h_access(const char *p, int m) {
    if (path_hidden(p)) { g_blockedPathCount++; errno = ENOENT; return -1; }
    return o_access(p, m);
}
static int h_open(const char *p, int f, ...) {
    mode_t m = 0;
    va_list ap; va_start(ap, f); m = va_arg(ap, int); va_end(ap);
    if (path_hidden(p)) { g_blockedPathCount++; errno = ENOENT; return -1; }
    return o_open(p, f, m);
}
static int h_openat(int fd, const char *p, int f, ...) {
    mode_t m = 0;
    va_list ap; va_start(ap, f); m = va_arg(ap, int); va_end(ap);
    if (path_hidden(p)) { g_blockedPathCount++; errno = ENOENT; return -1; }
    return o_openat(fd, p, f, m);
}
static FILE *h_fopen(const char *p, const char *mode) {
    if (path_hidden(p)) { g_blockedPathCount++; errno = ENOENT; return NULL; }
    return o_fopen_p(p, mode);
}
static DIR *h_opendir(const char *p) {
    if (path_hidden(p)) { g_blockedPathCount++; errno = ENOENT; return NULL; }
    return o_opendir(p);
}
static ssize_t h_readlink(const char *p, char *b, size_t l) {
    if (path_hidden(p)) { g_blockedPathCount++; errno = ENOENT; return -1; }
    return o_readlink(p, b, l);
}

#pragma mark - 2) debugger (sysctl)

static int (*o_sysctl)(int *, u_int, void *, size_t *, void *, size_t);
static int (*o_sysctlbyname)(const char *, void *, size_t *, void *, size_t);

static int h_sysctl(int *name, u_int namelen, void *oldp, size_t *oldlenp, void *newp, size_t newlen) {
    if (name && namelen >= 2 && name[0] == CTL_KERN &&
        (name[1] == KERN_PROCARGS || name[1] == KERN_PROCARGS2)) {
        g_sysctlBlockCount++;
        errno = ENOENT;
        return -1;
    }
    int r = o_sysctl(name, namelen, oldp, oldlenp, newp, newlen);
    if (r == 0 && name && namelen == 4 && name[0] == CTL_KERN && name[1] == KERN_PROC && oldp) {
        struct kinfo_proc *kp = (struct kinfo_proc *)oldp;
        size_t cnt = (oldlenp && *oldlenp) ? *oldlenp / sizeof(struct kinfo_proc) : 1;
        for (size_t i = 0; i < cnt; i++) kp[i].kp_proc.p_flag &= ~P_TRACED;
    }
    return r;
}

static int h_sysctlbyname(const char *n, void *oldp, size_t *oldlenp, void *newp, size_t newlen) {
    if (n && (strcmp(n, "kern.procargs2") == 0 || strcmp(n, "kern.procargs") == 0)) {
        g_sysctlBlockCount++;
        errno = ENOENT;
        return -1;
    }
    int r = o_sysctlbyname(n, oldp, oldlenp, newp, newlen);
    if (r == 0 && n && strcmp(n, "kern.proc.pid") == 0 && oldp) {
        struct kinfo_proc *kp = (struct kinfo_proc *)oldp;
        kp->kp_proc.p_flag &= ~P_TRACED;
    }
    return r;
}

#pragma mark - 3) dyld image list

static uint32_t (*o_image_count)(void);
static const char *(*o_image_name)(uint32_t);
static const struct mach_header *(*o_image_header)(uint32_t);

static uint32_t h_image_count(void) {
    uint32_t n = o_image_count(), c = 0;
    for (uint32_t i = 0; i < n; i++)
        if (!image_hidden(o_image_name(i))) c++;
    return c;
}

static const char *h_image_name(uint32_t idx) {
    uint32_t n = o_image_count(), c = 0;
    for (uint32_t i = 0; i < n; i++) {
        const char *nm = o_image_name(i);
        if (image_hidden(nm)) {
            g_hiddenImageCount++;
            continue;
        }
        if (c++ == idx) return nm;
    }
    return NULL;
}

static const struct mach_header *h_image_header(uint32_t idx) {
    uint32_t n = o_image_count(), c = 0;
    for (uint32_t i = 0; i < n; i++) {
        if (image_hidden(o_image_name(i))) continue;
        if (c++ == idx) return o_image_header(i);
    }
    return NULL;
}

#pragma mark - 4) pthread name (Frida)

static int (*o_pthread_getname_np)(pthread_t, char *, size_t);
static int h_pthread_getname_np(pthread_t t, char *buf, size_t len) {
    int r = o_pthread_getname_np(t, buf, len);
    if (r == 0 && buf) {
        if (strstr(buf, "gum-js") || strstr(buf, "gmain") || strstr(buf, "frida") ||
            strstr(buf, "pool-frida") || strstr(buf, "gum-js-loop"))
            snprintf(buf, len, "com.apple.main-thread");
    }
    return r;
}

#pragma mark - 5) ACE itself

typedef int (*tss_ischeat_t)(void);
static tss_ischeat_t o_ischeat;
static int h_ischeat(void) {
    if (o_ischeat) (void)o_ischeat();
    return 0;   // บังคับคืน 0 = ไม่เจอ cheat
}

#pragma mark - install

__attribute__((constructor))
static void tss_bypass_init(void) {
    @autoreleasepool {
        o_stat              = (int (*)(const char *, struct stat *))dlsym(RTLD_DEFAULT, "stat");
        o_lstat             = (int (*)(const char *, struct stat *))dlsym(RTLD_DEFAULT, "lstat");
        o_access            = (int (*)(const char *, int))dlsym(RTLD_DEFAULT, "access");
        o_open              = (int (*)(const char *, int, ...))dlsym(RTLD_DEFAULT, "open");
        o_openat            = (int (*)(int, const char *, int, ...))dlsym(RTLD_DEFAULT, "openat");
        o_fopen_p           = (FILE *(*)(const char *, const char *))dlsym(RTLD_DEFAULT, "fopen");
        o_opendir           = (DIR *(*)(const char *))dlsym(RTLD_DEFAULT, "opendir");
        o_readlink          = (ssize_t (*)(const char *, char *, size_t))dlsym(RTLD_DEFAULT, "readlink");
        o_sysctl            = (int (*)(int *, u_int, void *, size_t *, void *, size_t))dlsym(RTLD_DEFAULT, "sysctl");
        o_sysctlbyname      = (int (*)(const char *, void *, size_t *, void *, size_t))dlsym(RTLD_DEFAULT, "sysctlbyname");
        o_image_count       = (uint32_t (*)(void))dlsym(RTLD_DEFAULT, "_dyld_image_count");
        o_image_name        = (const char *(*)(uint32_t))dlsym(RTLD_DEFAULT, "_dyld_get_image_name");
        o_image_header      = (const struct mach_header *(*)(uint32_t))dlsym(RTLD_DEFAULT, "_dyld_get_image_header");
        o_pthread_getname_np = (int (*)(pthread_t, char *, size_t))dlsym(RTLD_DEFAULT, "pthread_getname_np");
        o_ischeat           = (tss_ischeat_t)dlsym(RTLD_DEFAULT, "_tss_sdk_ischeatpacket");

        struct rebinding rb[] = {
            {"stat",                (void *)h_stat,                 (void **)&o_stat},
            {"lstat",               (void *)h_lstat,                (void **)&o_lstat},
            {"access",              (void *)h_access,               (void **)&o_access},
            {"open",                (void *)h_open,                 (void **)&o_open},
            {"openat",              (void *)h_openat,               (void **)&o_openat},
            {"fopen",               (void *)h_fopen,                (void **)&o_fopen_p},
            {"opendir",             (void *)h_opendir,              (void **)&o_opendir},
            {"readlink",            (void *)h_readlink,             (void **)&o_readlink},
            {"sysctl",              (void *)h_sysctl,               (void **)&o_sysctl},
            {"sysctlbyname",        (void *)h_sysctlbyname,         (void **)&o_sysctlbyname},
            {"_dyld_image_count",   (void *)h_image_count,          (void **)&o_image_count},
            {"_dyld_get_image_name",(void *)h_image_name,           (void **)&o_image_name},
            {"_dyld_get_image_header",(void *)h_image_header,       (void **)&o_image_header},
            {"pthread_getname_np",  (void *)h_pthread_getname_np,   (void **)&o_pthread_getname_np},
        };

        rebind_symbols(rb, sizeof(rb) / sizeof(rb[0]));

        g_bypassReady     = true;
        g_bypassHookCount = (int)(sizeof(rb) / sizeof(rb[0]));
        g_aceIsCheatHooked = (o_ischeat != NULL);
    }
}
