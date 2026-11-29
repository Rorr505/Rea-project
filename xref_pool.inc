// xref_pool.inc — 自动在 dumper 结束后扫 __text, 找引用 FNamePool 的 ADRP 序列, 追加写入 ue_dump.txt
// 用法: 把本文件放在 dumper.mm 同目录, 在 dumper.mm 【最末尾】加一行:  #include "xref_pool.inc"
// 不需要改 dumper.mm 其它任何地方。

static void xrefPoolRun(void) {
    const uintptr_t kPoolOff = 0x618b4d0;      // Blocks[] = base+0x618b4d0
    const uintptr_t kTextOff = 0x6e20;         // __text 起点 (相对 base)
    const size_t    kTextSz  = 0x4d0a484;
    uintptr_t base = (uintptr_t)_dyld_get_image_header(0);
    NSMutableString* o = [NSMutableString string];
    [o appendFormat:@"\n==== XREF POOL  base=%p pool=%p ====\n", (void*)base, (void*)(base + kPoolOff)];

    uintptr_t pool  = base + kPoolOff;
    uintptr_t pageT = pool & ~(uintptr_t)0xFFF;
    uintptr_t text  = base + kTextOff;
    size_t words = kTextSz / 4;
    const size_t CHW = 1u << 18;
    std::vector<uint32_t> buf(CHW + 16);
    int matches = 0;
    uint32_t t = (uint32_t)(pool & 0xFFF);

    for (size_t s = 0; s < words && matches < 40; s += CHW) {
        size_t n = std::min<size_t>(CHW + 16, words - s);
        if (!sr(text + s * 4, buf.data(), n * 4)) continue;
        size_t lim = std::min<size_t>(CHW, n);
        for (size_t i = 0; i < lim && matches < 40; i++) {
            uint32_t ins = buf[i];
            if ((ins & 0x9F000000) != 0x90000000) continue;            // ADRP
            int64_t imm = (((ins >> 5) & 0x7FFFF) << 2) | ((ins >> 29) & 3);
            if (imm & (1 << 20)) imm -= (1 << 21);
            uintptr_t pc = text + (s + i) * 4;
            uintptr_t pg = (pc & ~(uintptr_t)0xFFF) + (uintptr_t)(imm * 4096);
            if (pg != pageT) continue;
            uint32_t rd = ins & 31;
            bool near = false;
            for (size_t k = 1; k <= 8 && i + k < n; k++) {
                uint32_t x = buf[i + k];
                if (((x >> 5) & 31) != rd) continue;
                uint32_t top = x & 0xFFC00000, off = 0;
                if (top == 0x91000000) off = (x >> 10) & 0xFFF;
                else if (top == 0xF9400000 || top == 0xF9000000) off = ((x >> 10) & 0xFFF) * 8;
                else if (top == 0xB9400000 || top == 0xB9000000) off = ((x >> 10) & 0xFFF) * 4;
                else continue;
                if (off + 0x30 >= t && off <= t + 0x30) near = true;
            }
            if (!near) continue;
            matches++;
            [o appendFormat:@"XREF #%d @ base+0x%llx\n", matches, (unsigned long long)(pc - base)];
            uintptr_t a = pc - 12 * 4;
            uint32_t w[64];
            if (!sr(a, w, sizeof w)) { [o appendString:@"  (unreadable)\n"]; continue; }
            for (int r = 0; r < 64; r += 4)
                [o appendFormat:@"  +0x%llx: %08x %08x %08x %08x\n",
                    (unsigned long long)(a + r * 4 - base), w[r], w[r+1], w[r+2], w[r+3]];
        }
    }
    [o appendFormat:@"xrefPool: matches=%d\n==== XREF END ====\n", matches];

    // dumper 结束后 g_fp 已关闭, 这里以追加方式写进同一个 ue_dump.txt (Share dump 会带上)
    FILE* f = fopen(g_path.UTF8String, "a");
    if (f) { fputs(o.UTF8String, f); fclose(f); }
    NSLog(@"[UED] xref done matches=%d", matches);
}

__attribute__((constructor))
static void xrefEntry(void) {
    NSThread* th = [[NSThread alloc] initWithBlock:^{
        @autoreleasepool {
            sleep(20);
            // 等主 dump 流程结束 (状态 2=done / 3=failed), 最多等 10 分钟
            for (int i = 0; i < 600 && (g_state == 0 || g_state == 1); i++) sleep(1);
            sleep(2);
            xrefPoolRun();
        }
    }];
    th.stackSize = 8u << 20;
    th.qualityOfService = NSQualityOfServiceUtility;
    [th start];
}
