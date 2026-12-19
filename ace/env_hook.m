#import "common.h"
#include <dirent.h>
#include <stdlib.h>
#include <fcntl.h>
#include <time.h>
#include <sys/param.h>
#include <pthread.h>

/*
 * 环境面 hook。
 * 依据对样本导入表的静态分析，ACE 在 iOS 上实际使用的环境检测原语是：
 *   sysctl / sysctlbyname  -> 反调试 (P_TRACED)、进程信息
 *   stat / lstat / access / opendir / readlink / fopen / open / statfs / getmntinfo
 *                          -> 越狱路径、挂载、符号链接、Flex 配置文件
 *   _dyld_image_count / _dyld_get_image_name / _dyld_get_image_header / dladdr / dlopen
 *                          -> 已加载模块枚举 (black_module_macho / crack_scaner_objvm)
 *   syscall / kill          -> 自杀式终止 (init 中发现 getpid()+kill(pid,9) 分支)
 *   getenv                  -> DYLD_INSERT_LIBRARIES
 * 这里逐项接管，让这些探测看到一台干净设备。
 */

static int g_env_installed = 0;
static pthread_mutex_t g_dyld_lock = PTHREAD_MUTEX_INITIALIZER;

/* ------------------------------ 镜像枚举 ------------------------------ */

static uint32_t (*orig_dyld_image_count)(void);
static const char *(*orig_dyld_get_image_name)(uint32_t);
static const struct mach_header *(*orig_dyld_get_image_header)(uint32_t);
static int (*orig_dladdr)(const void *addr, Dl_info *info);

static BOOL image_hidden(uint32_t idx)
{
    const char *name = orig_dyld_get_image_name ? orig_dyld_get_image_name(idx) : NULL;
    if (!name) return NO;
    return abd_banned_image(name);
}

/* 把可见序号 i 映射回原始序号；越界返回 UINT32_MAX */
static uint32_t raw_index_for_visible(uint32_t i)
{
    uint32_t total = orig_dyld_image_count ? orig_dyld_image_count() : 0;
    uint32_t seen = 0;
    for (uint32_t r = 0; r < total; r++) {
        if (image_hidden(r)) continue;
        if (seen == i) return r;
        seen++;
    }
    return UINT32_MAX;
}

static uint32_t my_dyld_image_count(void)
{
    uint32_t total = orig_dyld_image_count ? orig_dyld_image_count() : 0;
    uint32_t visible = 0;
    for (uint32_t r = 0; r < total; r++)
        if (!image_hidden(r)) visible++;
    return visible;
}

static const char *my_dyld_get_image_name(uint32_t i)
{
    uint32_t r = raw_index_for_visible(i);
    if (r == UINT32_MAX) return NULL;
    return orig_dyld_get_image_name(r);
}

static const struct mach_header *my_dyld_get_image_header(uint32_t i)
{
    uint32_t r = raw_index_for_visible(i);
    if (r == UINT32_MAX) return NULL;
    return orig_dyld_get_image_header(r);
}

/* 主可执行路径（用于伪造镜像归属） */
static const char *abd_exe_path(void)
{
    static char exe_path[PATH_MAX];
    static const char *slot = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        uint32_t size = sizeof(exe_path);
        if (_NSGetExecutablePath(exe_path, &size) != 0) {
            strlcpy(exe_path, "/var/containers/Bundle/Application/Game.app/Game", sizeof(exe_path));
        }
        slot = exe_path;
    });
    return slot;
}

static int my_dladdr(const void *addr, Dl_info *info)
{
    int ret = orig_dladdr ? orig_dladdr(addr, info) : 0;
    if (ret && info && info->dli_fname && abd_banned_image(info->dli_fname)) {
        /* 把注入模块伪装成主可执行文件，避免被归属判定抓到 */
        info->dli_fname = abd_exe_path();
    }
    return ret;
}

/* ------------------------------ 文件与目录 ------------------------------ */

typedef int (*stat_fn)(const char *, struct stat *);
typedef int (*access_fn)(const char *, int);
typedef FILE *(*fopen_fn)(const char *, const char *);
typedef int (*open_fn)(const char *, int, ...);
typedef int (*openat_fn)(int, const char *, int, ...);
typedef DIR *(*opendir_fn)(const char *);
typedef ssize_t (*readlink_fn)(const char *, char *, size_t);
typedef int (*statfs_fn)(const char *, struct statfs *);
typedef int (*getmntinfo_fn)(struct statfs **, int);

static stat_fn orig_stat, orig_lstat;
static access_fn orig_access;
static fopen_fn orig_fopen;
static open_fn orig_open;
static openat_fn orig_openat;
static opendir_fn orig_opendir;
static readlink_fn orig_readlink;
static statfs_fn orig_statfs, orig_statfs64;
static getmntinfo_fn orig_getmntinfo;

static int my_stat(const char *path, struct stat *sb)
{
    if (abd_banned_path(path)) { errno = ENOENT; return -1; }
    return orig_stat(path, sb);
}
static int my_lstat(const char *path, struct stat *sb)
{
    if (abd_banned_path(path)) { errno = ENOENT; return -1; }
    return orig_lstat(path, sb);
}
static int my_access(const char *path, int mode)
{
    if (abd_banned_path(path)) { errno = ENOENT; return -1; }
    return orig_access(path, mode);
}
static FILE *my_fopen(const char *path, const char *mode)
{
    if (abd_banned_path(path)) { errno = ENOENT; return NULL; }
    return orig_fopen(path, mode);
}
static int my_open(const char *path, int flags, ...)
{
    va_list ap; mode_t m = 0;
    if (flags & O_CREAT) { va_start(ap, flags); m = va_arg(ap, int); va_end(ap); }
    if (abd_banned_path(path)) { errno = ENOENT; return -1; }
    return orig_open(path, flags, m);
}
static int my_openat(int fd, const char *path, int flags, ...)
{
    va_list ap; mode_t m = 0;
    if (flags & O_CREAT) { va_start(ap, flags); m = va_arg(ap, int); va_end(ap); }
    if (abd_banned_path(path)) { errno = ENOENT; return -1; }
    return orig_openat(fd, path, flags, m);
}
static DIR *my_opendir(const char *path)
{
    if (abd_banned_path(path)) { errno = ENOENT; return NULL; }
    return orig_opendir(path);
}
static ssize_t my_readlink(const char *path, char *buf, size_t size)
{
    if (abd_banned_path(path)) { errno = ENOENT; return -1; }
    return orig_readlink(path, buf, size);
}
static int my_statfs(const char *path, struct statfs *buf)
{
    if (abd_banned_path(path)) { errno = ENOENT; return -1; }
    return orig_statfs(path, buf);
}
static int my_statfs64(const char *path, struct statfs *buf)
{
    if (abd_banned_path(path)) { errno = ENOENT; return -1; }
    return orig_statfs64(path, buf);
}
static int my_getmntinfo(struct statfs **mntbufp, int flags)
{
    int n = orig_getmntinfo(mntbufp, flags);
    if (n <= 0 || !mntbufp || !*mntbufp) return n;
    struct statfs *arr = *mntbufp;
    int w = 0;
    for (int r = 0; r < n; r++) {
        if (abd_banned_path(arr[r].f_mntonname) || abd_banned_path(arr[r].f_mntfromname)) {
            ACE_LOG("mount hidden: %s", arr[r].f_mntonname);
            continue;
        }
        if (w != r) arr[w] = arr[r];
        w++;
    }
    return w;
}

/* ------------------------------ 反调试 ------------------------------ */

typedef int (*sysctl_fn)(int *, u_int, void *, size_t *, void *, size_t);
typedef int (*sysctlbyname_fn)(const char *, void *, size_t *, void *, size_t);
typedef int (*ptrace_fn)(int, pid_t, caddr_t, int);
typedef long (*syscall_fn)(int, ...);
typedef int (*kill_fn)(pid_t, int);
typedef void (*exit_fn)(int);
typedef void (*abort_fn)(void);
typedef char *(*getenv_fn)(const char *);

static sysctl_fn orig_sysctl;
static sysctlbyname_fn orig_sysctlbyname;
static ptrace_fn orig_ptrace;
static syscall_fn orig_syscall;
static kill_fn orig_kill;
static exit_fn orig_exit;
static abort_fn orig_abort;
static getenv_fn orig_getenv;

#define KINFO_PROC_FLAG_OFFSET 32   /* kinfo_proc.kp_proc.p_flag，Darwin/arm64 稳定偏移 */
#define P_TRACED_FLAG 0x00000800

static void scrub_ptraced(void *buf, size_t *len)
{
    if (!buf || !len || *len < KINFO_PROC_FLAG_OFFSET + sizeof(uint32_t)) return;
    uint32_t *pflag = (uint32_t *)((uint8_t *)buf + KINFO_PROC_FLAG_OFFSET);
    if (*pflag & P_TRACED_FLAG) {
        *pflag &= ~P_TRACED_FLAG;
        ACE_LOG("P_TRACED scrubbed");
    }
}

static int my_sysctl(int *name, u_int namelen, void *oldp, size_t *oldlenp, void *newp, size_t newlen)
{
    int ret = orig_sysctl(name, namelen, oldp, oldlenp, newp, newlen);
    if (ret == 0 && name && namelen >= 3 && name[0] == CTL_KERN && name[1] == KERN_PROC) {
        scrub_ptraced(oldp, oldlenp);
    }
    return ret;
}

static int my_sysctlbyname(const char *name, void *oldp, size_t *oldlenp, void *newp, size_t newlen)
{
    int ret = orig_sysctlbyname(name, oldp, oldlenp, newp, newlen);
    if (ret == 0 && name && strcmp(name, "kern.proc.pid") == 0) {
        scrub_ptraced(oldp, oldlenp);
    }
    return ret;
}

static int my_ptrace(int request, pid_t pid, caddr_t addr, int data)
{
    ACE_LOG("ptrace(%d) blocked", request);
    return 0;
}

static long my_syscall(int number, ...)
{
    va_list ap;
    void *a1, *a2, *a3, *a4, *a5, *a6;
    va_start(ap, number);
    a1 = va_arg(ap, void *); a2 = va_arg(ap, void *); a3 = va_arg(ap, void *);
    a4 = va_arg(ap, void *); a5 = va_arg(ap, void *); a6 = va_arg(ap, void *);
    va_end(ap);
    if (number == 26) { /* SYS_ptrace */
        ACE_LOG("syscall(ptrace) blocked");
        return 0;
    }
    if (!orig_syscall) { errno = ENOSYS; return -1; }
    return orig_syscall(number, a1, a2, a3, a4, a5, a6);
}

/* ACE 在检测命中时会 kill 自己（init 内 getpid + kill(pid, 9) 分支），这里挡掉 */
static int my_kill(pid_t pid, int sig)
{
    if (pid == getpid() && (sig == SIGKILL || sig == SIGSTOP || sig == SIGABRT)) {
        ACE_LOG("self-kill(%d) blocked", sig);
        return 0;
    }
    return orig_kill(pid, sig);
}

static void my_exit(int code)
{
    if (abd_addr_in_ace(__builtin_return_address(0))) {
        ACE_LOG("exit(%d) from ace blocked", code);
        return;
    }
    orig_exit(code);
}

static void my_abort(void)
{
    if (abd_addr_in_ace(__builtin_return_address(0))) {
        ACE_LOG("abort from ace blocked");
        return;
    }
    orig_abort();
}

static char *my_getenv(const char *name)
{
    if (name && (strcmp(name, "DYLD_INSERT_LIBRARIES") == 0 ||
                 strcmp(name, "DYLD_LIBRARY_PATH") == 0 ||
                 strcmp(name, "DYLD_FRAMEWORK_PATH") == 0)) {
        return NULL;
    }
    return orig_getenv(name);
}

/* ------------------------------ 安装 ------------------------------ */

#define HK(fn, repl, orig)                                                     \
    do {                                                                       \
        if (fn && DobbyHook((void *)(fn), (void *)(repl), (void **)&(orig)) != 0) \
            ACE_LOG("hook failed: %s", #orig);                                 \
    } while (0)

void abd_install_env_hooks(void)
{
    if (g_env_installed) return;
    g_env_installed = 1;

    /* 镜像枚举 —— 先装，后面所有检测都依赖它 */
    orig_dyld_image_count      = (uint32_t (*)(void))dlsym(RTLD_DEFAULT, "_dyld_image_count");
    orig_dyld_get_image_name   = (const char *(*)(uint32_t))dlsym(RTLD_DEFAULT, "_dyld_get_image_name");
    orig_dyld_get_image_header = (const struct mach_header *(*)(uint32_t))dlsym(RTLD_DEFAULT, "_dyld_get_image_header");
    orig_dladdr                = (int (*)(const void *, Dl_info *))dlsym(RTLD_DEFAULT, "dladdr");
    HK(orig_dyld_image_count, my_dyld_image_count, orig_dyld_image_count);
    HK(orig_dyld_get_image_name, my_dyld_get_image_name, orig_dyld_get_image_name);
    HK(orig_dyld_get_image_header, my_dyld_get_image_header, orig_dyld_get_image_header);
    HK(orig_dladdr, my_dladdr, orig_dladdr);

    /* 文件系统 */
    orig_stat     = (stat_fn)dlsym(RTLD_DEFAULT, "stat");
    orig_lstat    = (stat_fn)dlsym(RTLD_DEFAULT, "lstat");
    orig_access   = (access_fn)dlsym(RTLD_DEFAULT, "access");
    orig_fopen    = (fopen_fn)dlsym(RTLD_DEFAULT, "fopen");
    orig_open     = (open_fn)dlsym(RTLD_DEFAULT, "open");
    orig_openat   = (openat_fn)dlsym(RTLD_DEFAULT, "openat");
    orig_opendir  = (opendir_fn)dlsym(RTLD_DEFAULT, "opendir");
    orig_readlink = (readlink_fn)dlsym(RTLD_DEFAULT, "readlink");
    orig_statfs   = (statfs_fn)dlsym(RTLD_DEFAULT, "statfs");
    orig_statfs64 = (statfs_fn)dlsym(RTLD_DEFAULT, "statfs64");
    orig_getmntinfo = (getmntinfo_fn)dlsym(RTLD_DEFAULT, "getmntinfo");
    HK(orig_stat, my_stat, orig_stat);
    HK(orig_lstat, my_lstat, orig_lstat);
    HK(orig_access, my_access, orig_access);
    HK(orig_fopen, my_fopen, orig_fopen);
    HK(orig_open, my_open, orig_open);
    HK(orig_openat, my_openat, orig_openat);
    HK(orig_opendir, my_opendir, orig_opendir);
    HK(orig_readlink, my_readlink, orig_readlink);
    HK(orig_statfs, my_statfs, orig_statfs);
    if (orig_statfs64) HK(orig_statfs64, my_statfs64, orig_statfs64);
    HK(orig_getmntinfo, my_getmntinfo, orig_getmntinfo);

    /* 进程与调试 */
    orig_sysctl = (sysctl_fn)dlsym(RTLD_DEFAULT, "sysctl");
    orig_sysctlbyname = (sysctlbyname_fn)dlsym(RTLD_DEFAULT, "sysctlbyname");
    orig_ptrace = (ptrace_fn)dlsym(RTLD_DEFAULT, "ptrace");
    orig_syscall = (syscall_fn)dlsym(RTLD_DEFAULT, "syscall");
    orig_kill = (kill_fn)dlsym(RTLD_DEFAULT, "kill");
    orig_exit = (exit_fn)dlsym(RTLD_DEFAULT, "exit");
    orig_abort = (abort_fn)dlsym(RTLD_DEFAULT, "abort");
    orig_getenv = (getenv_fn)dlsym(RTLD_DEFAULT, "getenv");
    HK(orig_sysctl, my_sysctl, orig_sysctl);
    HK(orig_sysctlbyname, my_sysctlbyname, orig_sysctlbyname);
    if (orig_ptrace) HK(orig_ptrace, my_ptrace, orig_ptrace);
    HK(orig_syscall, my_syscall, orig_syscall);
    HK(orig_kill, my_kill, orig_kill);
    HK(orig_exit, my_exit, orig_exit);
    HK(orig_abort, my_abort, orig_abort);
    HK(orig_getenv, my_getenv, orig_getenv);

    ACE_LOG("env hooks installed");
}