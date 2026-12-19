#ifndef ACEBYPASS_COMMON_H
#define ACEBYPASS_COMMON_H

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <objc/runtime.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <sys/types.h>
#import <sys/stat.h>
#import <sys/sysctl.h>
#import <sys/mount.h>
#import <sys/socket.h>
#import <netinet/in.h>
#import <signal.h>
#import <unistd.h>
#import <errno.h>
#import <stdio.h>
#import <string.h>

/* Dobby: CI copies header into dobby/include; fallback decls if missing. */
#if __has_include("dobby.h")
#include "dobby.h"
#elif __has_include(<dobby.h>)
#include <dobby.h>
#else
#ifdef __cplusplus
extern "C" {
#endif
int DobbyHook(void *address, void *replace_func, void **origin_func);
int DobbyDestroy(void *address);
#ifdef __cplusplus
}
#endif
#endif

#define ACE_BYPASS_VERSION "1.0.0"

/* 全局调试日志开关：默认关闭，避免 ACE 扫描 stderr / log 文件时命中自身标记 */
extern int g_ace_verbose;
#define ACE_LOG(...) do { if (g_ace_verbose) fprintf(stderr, "[acebypass] " __VA_ARGS__); } while (0)

/* 在所有已加载镜像（含隐藏镜像）里按名字找符号 */
void *abd_dlsym(const char *name);

/* 判断某个地址是否位于 ACE / 反作弊模块内部 */
BOOL abd_addr_in_ace(void *addr);

/* 路径 / 镜像名黑名单判定 */
BOOL abd_banned_path(const char *path);
BOOL abd_banned_image(const char *image_name);

/* 安装各模块 hook（幂等，可重复调用） */
void abd_install_env_hooks(void);
void abd_install_ace_hooks(void);
void abd_install_ui_hooks(void);

/* ObjC swizzle 工具：把 cls 的 sel 换成 replacement，返回原 IMP */
IMP abd_swizzle(Class cls, SEL sel, IMP replacement, const char *tag);

#endif