// gotpatch.h — 运行时 GOT/import 表重绑（支持 iOS 15+ chained fixups）
#ifndef GOTPATCH_H
#define GOTPATCH_H

#include <stddef.h>

typedef struct {
    const char *symbol;   // 如 "sysctl"、"ptrace"、"stat"
    void       *replacement;
    void      **original; // 可传 NULL；非 NULL 时回填原地址
} acp_hook;

/*
 * acp_rebind_image: 只在指定镜像（按路径后缀匹配，如 "tersafe.framework/tersafe"）
 * 内部改写其 import 指针表。这样不会往目标 __TEXT 写任何机器码，
 * 目标自己的 inline-hook opcode 扫描（ms_set_inlie_hook / inline_hook_opcode_dismatch）
 * 与 __TEXT CRC 自校验都不会看到变化。
 * 返回成功替换的条目数。
 */
int acp_rebind_image(const char *image_path_suffix, acp_hook *hooks, size_t count);

/* 把镜像内某地址区间改为可写（__DATA_CONST 在 iOS15+ 是只读的） */
int acp_make_writable(void *addr, size_t len);

#endif