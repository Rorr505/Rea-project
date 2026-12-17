// gotpatch.c — 针对 ACE / tersafe 的 import 表重绑实现
// 设计要点：
//   1) 只改指针（__DATA_CONST / __DATA 中的 import 槽），不写任何机器码；
//   2) 同时支持老式 __la_symbol_ptr/__nl_symbol_ptr 与 iOS 15+ 的 LC_DYLD_CHAINED_FIXUPS；
//   3) 目标镜像按路径后缀定位，避免误伤系统库。
#include "gotpatch.h"

#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>
#include <mach/mach.h>
#include <string.h>
#include <stdint.h>
#include <stdlib.h>
#include <stdio.h>
#include <dlfcn.h>

#ifndef LC_DYLD_CHAINED_FIXUPS
#define LC_DYLD_CHAINED_FIXUPS 0x80000034
#endif

struct cf_header {
    uint32_t fixups_version;
    uint32_t starts_offset;
    uint32_t imports_offset;
    uint32_t symbols_offset;
    uint32_t imports_count;
    uint32_t imports_format;
    uint32_t symbols_format;
};

struct cf_seg_info {
    uint32_t size;
    uint16_t page_size;
    uint16_t pointer_format;
    uint64_t segment_offset;
    uint32_t max_valid_pointer;
    uint16_t page_count;
    uint16_t page_start[1];
};

#define ACP_NONE 0xFFFF

int acp_make_writable(void *addr, size_t len)
{
    vm_address_t start = (vm_address_t)addr & ~(vm_address_t)(vm_page_size - 1);
    vm_address_t end   = ((vm_address_t)addr + len + vm_page_size - 1)
                          & ~(vm_address_t)(vm_page_size - 1);
    kern_return_t kr = vm_protect(mach_task_self(), start, end - start, FALSE,
                                  VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
    return kr == KERN_SUCCESS ? 0 : -1;
}

static const char *import_name(const struct cf_header *cf, uint32_t ordinal,
                               const uint8_t *base)
{
    const uint8_t *imports = base + sizeof(*cf) + cf->imports_offset;
    const char    *symbols = (const char *)(base + sizeof(*cf) + cf->symbols_offset);
    uint32_t name_off = 0;

    if (cf->imports_format == 1 || cf->imports_format == 2) {          // DYLD_CHAINED_IMPORT
        uint32_t raw = ((const uint32_t *)imports)[ordinal];
        name_off = raw >> 9;                                            // 去掉 lib_ordinal:8 + weak:1
    } else if (cf->imports_format == 3) {                               // ADDEND64
        uint64_t raw = ((const uint64_t *)imports)[ordinal];
        name_off = (uint32_t)(raw >> 32);
    } else {
        return NULL;
    }
    return symbols + name_off;
}

// 遍历 chained fixups，对每个 bind 槽回调
typedef void (*cf_slot_cb)(void *slot, const char *name, void *ctx);

static void walk_chain(uint8_t *page, uint16_t format, int start, cf_slot_cb cb,
                       const struct cf_header *cf, const uint8_t *cfbase, void *ctx,
                       uint8_t *segbase)
{
    int offset = start & 0x7FF;
    while (offset != 0x7FF && offset < 0x1000) {
        uint64_t *slot = (uint64_t *)(page + offset);
        uint64_t v = *slot;
        uint32_t ordinal;
        int next;

        switch (format) {
        case 1: // DYLD_CHAINED_PTR_64
        case 2: // DYLD_CHAINED_PTR_64_OFFSET
            next = (int)((v >> 51) & 0x7FF);
            if (v & (1ull << 63)) {
                ordinal = (uint32_t)(v & 0xFFFF);
                const char *nm = import_name(cf, ordinal, cfbase);
                if (nm) cb(segbase ? slot : slot, nm, ctx);
            }
            break;
        case 9:   // DYLD_CHAINED_PTR_ARM64E
        case 12:  // DYLD_CHAINED_PTR_ARM64E_USERLAND24
            next = (int)((v >> 51) & 0x7FF);
            if (v & (1ull << 62)) {
                ordinal = (uint32_t)(v & 0x00FFFFFF);
                const char *nm = import_name(cf, ordinal, cfbase);
                if (nm) cb(slot, nm, ctx);
            }
            break;
        default:
            return;
        }
        if (next == 0 || next == 0x7FF) break;
        offset = next;
    }
}

struct rebind_ctx {
    acp_hook *hooks;
    size_t    count;
    int       hit;
};

static void slot_cb(void *slot, const char *name, void *ctxp)
{
    struct rebind_ctx *c = (struct rebind_ctx *)ctxp;
    if (name[0] == '_') name++;      // Mach-O 符号带前导下划线

    for (size_t i = 0; i < c->count; i++) {
        if (strcmp(c->hooks[i].symbol, name) != 0) continue;

        uint64_t *p = (uint64_t *)slot;
        /*
         * 重要：如果是 lazy binding，槽里现在放的是 __stub_helper 的地址，
         * 不是真实函数。所以原函数地址一律用 dlsym(RTLD_DEFAULT) 取，
         * 绝不把槽里的值当 original（否则调用链会自己递归）。
         */
        if (c->hooks[i].original) {
            void *real = dlsym(RTLD_DEFAULT, c->hooks[i].symbol);
            *c->hooks[i].original = real ? real : (void *)*p;
        }
        acp_make_writable(slot, sizeof(uint64_t));
        *p = (uint64_t)c->hooks[i].replacement;
        c->hit++;
        break;
    }
}

int acp_rebind_image(const char *suffix, acp_hook *hooks, size_t count)
{
    uint32_t n = _dyld_image_count();
    for (uint32_t i = 0; i < n; i++) {
        const char *path = _dyld_get_image_name(i);
        if (!path) continue;
        size_t lp = strlen(path), ls = strlen(suffix);
        if (lp < ls || strcmp(path + lp - ls, suffix) != 0) continue;

        const struct mach_header_64 *mh = (const struct mach_header_64 *)_dyld_get_image_header(i);
        intptr_t slide = _dyld_get_image_vmaddr_slide(i);
        const uint8_t *lc = (const uint8_t *)mh + sizeof(struct mach_header_64);
        const uint8_t *base = (const uint8_t *)mh - slide;   // 未滑动基址

        const struct symtab_command   *symtab = NULL;
        const struct dysymtab_command *dysym  = NULL;
        const struct linkedit_data_command *chained = NULL;
        uint64_t seg_vmaddr[64]; uint8_t *seg_base[64]; uint64_t seg_vmsize[64];
        int nseg = 0;

        for (uint32_t k = 0; k < mh->ncmds; k++) {
            const struct load_command *cmd = (const struct load_command *)(lc + 0);
            switch (cmd->cmd) {
            case LC_SEGMENT_64: {
                const struct segment_command_64 *s = (const struct segment_command_64 *)lc;
                if (nseg < 64) {
                    seg_vmaddr[nseg] = s->vmaddr;
                    seg_vmsize[nseg] = s->vmsize;
                    seg_base[nseg]  = (uint8_t *)(s->vmaddr + slide);
                    nseg++;
                }
                break;
            }
            case LC_SYMTAB:   symtab = (const struct symtab_command *)lc; break;
            case LC_DYSYMTAB: dysym  = (const struct dysymtab_command *)lc; break;
            case LC_DYLD_CHAINED_FIXUPS: chained = (const struct linkedit_data_command *)lc; break;
            }
            lc += cmd->cmdsize;
        }

        struct rebind_ctx ctx = { hooks, count, 0 };

        if (chained) {
            const uint8_t *cfbase = base + chained->dataoff;
            const struct cf_header *cf = (const struct cf_header *)cfbase;
            if (cf->fixups_version == 0) {
                const uint8_t *starts = cfbase + sizeof(*cf) + cf->starts_offset;
                uint32_t seg_count = *(const uint32_t *)starts;
                const int32_t *seg_off = (const int32_t *)(starts + 4);
                for (uint32_t si = 0; si < seg_count && si < (uint32_t)nseg; si++) {
                    if (seg_off[si] <= 0) continue;
                    const struct cf_seg_info *info =
                        (const struct cf_seg_info *)(starts + seg_off[si]);
                    if (info->page_size == 0) continue;
                    for (uint16_t pi = 0; pi < info->page_count; pi++) {
                        uint16_t st = info->page_start[pi];
                        if (st == ACP_NONE) continue;
                        uint8_t *page = seg_base[si] + (uint64_t)pi * info->page_size;
                        if (st & 0x8000) {
                            // 多链起点表（极罕见），跳过
                            continue;
                        }
                        walk_chain(page, info->pointer_format, st, slot_cb, cf, cfbase,
                                   &ctx, seg_base[si]);
                    }
                }
            }
        } else if (symtab && dysym) {
            const struct nlist_64 *sym = (const struct nlist_64 *)(base + symtab->symoff);
            const char *strtab = (const char *)(base + symtab->stroff);
            const uint32_t *indirect = (const uint32_t *)(base + dysym->indirectsymoff);
            const uint8_t *sects = (const uint8_t *)mh + sizeof(struct mach_header_64);
            uint32_t left = mh->ncmds;
            while (left--) {
                const struct load_command *cmd = (const struct load_command *)sects;
                if (cmd->cmd == LC_SEGMENT_64) {
                    const struct segment_command_64 *s = (const struct segment_command_64 *)sects;
                    const struct section_64 *sec = (const struct section_64 *)(s + 1);
                    for (uint32_t j = 0; j < s->nsects; j++, sec++) {
                        if (strcmp(sec->sectname, "__la_symbol_ptr") != 0 &&
                            strcmp(sec->sectname, "__nl_symbol_ptr") != 0) continue;
                        void **slots = (void **)(sec->addr + slide);
                        for (uint32_t x = 0; x < sec->size / sizeof(void *); x++) {
                            uint32_t idx = indirect[sec->reserved1 + x];
                            if (idx == INDIRECT_SYMBOL_LOCAL || idx == INDIRECT_SYMBOL_ABS) continue;
                            const char *nm = strtab + sym[idx].n_un.n_strx;
                            if (nm[0] == '_') nm++;
                            slot_cb(&slots[x], nm, &ctx);
                        }
                    }
                }
                sects += cmd->cmdsize;
            }
        }
        return ctx.hit;
    }
    return -1;   // 镜像未加载
}