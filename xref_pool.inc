// xref_pool.inc v3 — แสดงผู้เรียก getter ของ Blocks[] ทั้ง BL และ B (ไม่กรอง) พร้อมโค้ดรอบๆ ยาวขึ้น
static void xrefPoolRun(void) {
    const uintptr_t kGetter  = 0x1e76c08;
    const uintptr_t kTextOff = 0x6e20;
    const size_t    kTextSz  = 0x4d0a484;
    uintptr_t base = (uintptr_t)_dyld_get_image_header(0);
    NSMutableString* o = [NSMutableString string];
    [o appendFormat:@"\n==== XREF4 base=%p getter=base+0x%llx ====\n", (void*)base, (unsigned long long)kGetter];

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
            uint32_t op = ins & 0xFC000000;
            if (op != 0x94000000 && op != 0x14000000) continue;        // BL / B
            int64_t imm = ins & 0x03FFFFFF;
            if (imm & 0x02000000) imm -= 0x04000000;
            uintptr_t pc = text + (s + i) * 4;
            if (pc + (uintptr_t)(imm * 4) != tgt) continue;
            total++;
            if (shown >= 8) continue;
            shown++;
            uintptr_t a = pc - 24 * 4;
            uint32_t w[96];
            if (!sr(a, w, sizeof w)) { [o appendString:@"  (unreadable)\n"]; continue; }
            [o appendFormat:@"CALL #%d (%s) @ base+0x%llx\n", shown, op == 0x94000000 ? "BL" : "B",
                (unsigned long long)(pc - base)];
            for (int r = 0; r < 96; r += 4)
                [o appendFormat:@"  +0x%llx: %08x %08x %08x %08x\n",
                    (unsigned long long)(a + r * 4 - base), w[r], w[r+1], w[r+2], w[r+3]];
        }
    }

    // ---- 额外诊断: pool 周围原始字节 (key 可能就在附近) + 前几个 UObject 原始数据 ----
    {
        uintptr_t pool = base + 0x618b4c0;
        [o appendFormat:@"-- POOL RAW @%p (pool-0x40 .. pool+0x1a0)\n", (void*)pool];
        uint8_t pb[0x1e0];
        if (sr(pool - 0x40, pb, sizeof pb))
            for (int r = 0; r < (int)sizeof pb; r += 16) {
                NSMutableString* h = [NSMutableString string];
                for (int k = 0; k < 16; k++) [h appendFormat:@"%02x ", pb[r + k]];
                [o appendFormat:@"  %p %@\n", (void*)(pool - 0x40 + r), h];
            }
        uintptr_t uarr = base + 0x6303340, objs = 0, c0 = 0;
        rd(uarr + 0x10, objs);
        [o appendFormat:@"-- UOBJARRAY @%p ObjObjects=%p\n", (void*)uarr, (void*)objs];
        if (rd(objs, c0) && c0) {
            for (int k = 0; k < 12; k++) {
                uintptr_t ob = 0;
                if (!rd(c0 + (uintptr_t)k * 0x18, ob) || !ob) { [o appendFormat:@"  item%d null\n", k]; continue; }
                uint8_t ub[0x40];
                if (!sr(ob, ub, sizeof ub)) { [o appendFormat:@"  item%d obj=%p unreadable\n", k, (void*)ob]; continue; }
                NSMutableString* h = [NSMutableString string];
                for (int q = 0; q < 0x40; q++) [h appendFormat:@"%02x%s", ub[q], (q % 8 == 7) ? " " : ""];
                [o appendFormat:@"  item%d obj=%p %@\n", k, (void*)ob, h];
            }
        }
    }
    [o appendFormat:@"xref4: total callers(BL+B)=%d shown=%d\n==== XREF4 END ====\n", total, shown];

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
