// xref_pool.inc v2 — หา BL ที่เรียก getter ของ Blocks[] (base+0x1e76c08) แล้วล็อกโค้ดรอบๆ
// แทนที่ไฟล์เดิมได้เลย ไม่ต้องแก้ dumper.mm เพิ่ม (ยังต้องมี #include "xref_pool.inc" ท้ายไฟล์)

static void xrefPoolRun(void) {
    const uintptr_t kGetter  = 0x1e76c08;      // ฟังก์ชันที่คืน &Blocks[]
    const uintptr_t kTextOff = 0x6e20;
    const size_t    kTextSz  = 0x4d0a484;
    uintptr_t base = (uintptr_t)_dyld_get_image_header(0);
    NSMutableString* o = [NSMutableString string];
    [o appendFormat:@"\n==== XREF2 base=%p getter=base+0x%llx ====\n", (void*)base, (unsigned long long)kGetter];

    uintptr_t text = base + kTextOff;
    uintptr_t tgt  = base + kGetter;
    size_t words = kTextSz / 4;
    const size_t CHW = 1u << 18;
    std::vector<uint32_t> buf(CHW + 16);
    int total = 0, shown = 0;

    for (size_t s = 0; s < words; s += CHW) {
        size_t n = std::min<size_t>(CHW + 16, words - s);
        if (!sr(text + s * 4, buf.data(), n * 4)) continue;
        size_t lim = std::min<size_t>(CHW, n);
        for (size_t i = 0; i < lim; i++) {
            uint32_t ins = buf[i];
            if ((ins & 0xFC000000) != 0x94000000) continue;            // BL
            int64_t imm = ins & 0x03FFFFFF;
            if (imm & 0x02000000) imm -= 0x04000000;
            uintptr_t pc = text + (s + i) * 4;
            if (pc + (uintptr_t)(imm * 4) != tgt) continue;
            total++;
            // 只展示窗口内含 LSR #16 (idx>>16) 的调用点, 最多 25 个
            uint32_t w[64];
            uintptr_t a = pc - 16 * 4;
            if (!sr(a, w, sizeof w)) continue;
            bool lsr = false;
            for (int k = 0; k < 64; k++)
                if ((w[k] & 0x7FFFFC00) == 0x53107C00 ||               // LSR Wd,Wn,#16
                    (w[k] & 0xFFFFFC00) == 0xD350FC00) lsr = true;     // LSR Xd,Xn,#16
            if (!lsr || shown >= 25) continue;
            shown++;
            [o appendFormat:@"CALL #%d @ base+0x%llx\n", shown, (unsigned long long)(pc - base)];
            for (int r = 0; r < 64; r += 4)
                [o appendFormat:@"  +0x%llx: %08x %08x %08x %08x\n",
                    (unsigned long long)(a + r * 4 - base), w[r], w[r+1], w[r+2], w[r+3]];
        }
    }
    [o appendFormat:@"xref2: total callers=%d shown=%d\n==== XREF2 END ====\n", total, shown];

    FILE* f = fopen(g_path.UTF8String, "a");
    if (f) { fputs(o.UTF8String, f); fclose(f); }
}

__attribute__((constructor))
static void xrefEntry(void) {
    NSThread* th = [[NSThread alloc] initWithBlock:^{
        @autoreleasepool {
            sleep(20);
            for (int i = 0; i < 600 && (g_state == 0 || g_state == 1); i++) sleep(1);
            sleep(2);
            xrefPoolRun();
        }
    }];
    th.stackSize = 8u << 20;
    th.qualityOfService = NSQualityOfServiceUtility;
    [th start];
}
