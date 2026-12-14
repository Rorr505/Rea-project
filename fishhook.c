// fishhook.c — 精简但完整的 fishhook 实现 (based on Facebook fishhook, BSD)
// 支持 arm64 iOS 的 __DATA / __DATA_CONST 中的 S_LAZY_SYMBOL_POINTERS /
// S_NON_LAZY_SYMBOL_POINTERS rebinding。
//
// 用法:
//   struct rebinding rb[] = {{"stat", (void*)my_stat, (void**)&orig_stat}};
//   rebind_symbols(rb, 1);

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <stdbool.h>
#include <limits.h>
#include <sys/mman.h>
#include <unistd.h>
#include <mach/mach.h>
#include <mach-o/dyld.h>
#include <mach-o/loader.h>
#include <mach-o/nlist.h>

#include "fishhook.h"

struct rebindings_entry {
    struct rebinding *rebindings;
    size_t count;
    struct rebindings_entry *next;
};
static struct rebindings_entry *rebindings_head;

static int prepend_rebindings(struct rebindings_entry **head,
                              struct rebinding rebindings[], size_t n) {
    struct rebindings_entry *e = malloc(sizeof(*e));
    if (!e) return -1;
    e->rebindings = malloc(sizeof(*rebindings) * n);
    if (!e->rebindings) { free(e); return -1; }
    memcpy(e->rebindings, rebindings, sizeof(*rebindings) * n);
    e->count = n;
    e->next = *head;
    *head = e;
    return 0;
}

// sect: S_LAZY_SYMBOL_POINTERS / S_NON_LAZY_SYMBOL_POINTERS
// indirect_symtab: __LINKEDIT 中的 indirect symbol table 基址
static void perform_rebinding_with_section(struct section_64 *sect,
                                           intptr_t slide,
                                           struct nlist_64 *symtab,
                                           char *strtab,
                                           uint32_t *indirect_symtab) {
    // 该 section 在 indirect symbol table 中的起始下标
    uint32_t *indirect_symbol_indices = indirect_symtab + sect->reserved1;
    // 运行时绑定指针数组 = slide + section 文件偏移
    void **indirect_symbol_bindings = (void **)((uintptr_t)slide + (uintptr_t)sect->offset);
    size_t count = sect->size / sizeof(void *);

    for (size_t i = 0; i < count; i++) {
        uint32_t sym_index = indirect_symbol_indices[i];
        if (sym_index >= (uint32_t)INT_MAX) continue;   // INDIRECT_SYMBOL_LOCAL / ABS
        struct nlist_64 *sym = symtab + sym_index;
        if (sym->n_un.n_strx == 0 || sym->n_un.n_strx >= (uint32_t)INT_MAX) continue;
        const char *name = strtab + sym->n_un.n_strx;

        for (struct rebindings_entry *cur = rebindings_head; cur; cur = cur->next) {
            for (size_t j = 0; j < cur->count; j++) {
                if (strcmp(cur->rebindings[j].name, name) != 0) continue;
                // 不再覆盖已被别人 hook 过的入口，保持第一次替换
                if (cur->rebindings[j].replaced &&
                    *cur->rebindings[j].replaced == NULL) {
                    *cur->rebindings[j].replaced = indirect_symbol_bindings[i];
                }
                uintptr_t page = (uintptr_t)&indirect_symbol_bindings[i] & ~(uintptr_t)(PAGE_SIZE - 1);
                vm_protect(mach_task_self(), page, PAGE_SIZE, false,
                           VM_PROT_READ | VM_PROT_WRITE | VM_PROT_COPY);
                indirect_symbol_bindings[i] = cur->rebindings[j].replacement;
            }
        }
    }
}

static void rebind_image(intptr_t slide, const struct mach_header_64 *header,
                         const struct symtab_command *symtab) {
    struct nlist_64 *symtab_nl = (struct nlist_64 *)((uintptr_t)slide + symtab->symoff);
    char *strtab = (char *)((uintptr_t)slide + symtab->stroff);
    uint32_t *indirect_symtab = (uint32_t *)((uintptr_t)slide + symtab->indirectsymoff);

    const struct load_command *cmd =
        (const struct load_command *)((uintptr_t)header + sizeof(struct mach_header_64));
    for (uint32_t i = 0; i < header->ncmds; i++) {
        if (cmd->cmd == LC_SEGMENT_64) {
            const struct segment_command_64 *seg = (const struct segment_command_64 *)cmd;
            struct section_64 *sect = (struct section_64 *)(seg + 1);
            for (uint32_t s = 0; s < seg->nsects; s++, sect++) {
                uint32_t type = sect->flags & SECTION_TYPE;
                if (type == S_LAZY_SYMBOL_POINTERS || type == S_NON_LAZY_SYMBOL_POINTERS) {
                    perform_rebinding_with_section(sect, slide, symtab_nl, strtab, indirect_symtab);
                }
            }
        }
        cmd = (const struct load_command *)((uintptr_t)cmd + cmd->cmdsize);
    }
}

static void rebind_image_cb(const struct mach_header *mh, intptr_t slide) {
    if (!rebindings_head) return;
    const struct mach_header_64 *header = (const struct mach_header_64 *)mh;
    if (header->magic != MH_MAGIC_64) return;
    const struct load_command *cmd = (const struct load_command *)(header + 1);
    for (uint32_t i = 0; i < header->ncmds; i++) {
        if (cmd->cmd == LC_SYMTAB) {
            rebind_image(slide, header, (const struct symtab_command *)cmd);
            return;
        }
        cmd = (const struct load_command *)((uintptr_t)cmd + cmd->cmdsize);
    }
}

int rebind_symbols(struct rebinding rebindings[], size_t n) {
    if (prepend_rebindings(&rebindings_head, rebindings, n) != 0) return -1;
    uint32_t c = _dyld_image_count();
    for (uint32_t i = 0; i < c; i++)
        rebind_image_cb(_dyld_get_image_header(i), _dyld_get_image_vmaddr_slide(i));
    return 0;
}