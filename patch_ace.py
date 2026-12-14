#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""
patch_ace.py — 腾讯 ACE / TSS iOS 组件静态补丁工具 (tersafe)

用法:
    python3 patch_ace.py tersafe                # 自动识别 fat/thin 并输出 tersafe.patched
    python3 patch_ace.py tersafe -o out.bin

补丁内容 (arm64 切片, 文件偏移 == 虚拟地址, 因为 __TEXT 段 vmaddr=0):
    0x153BD8  sub sp,sp,#0x1e0 ...      (越狱检测 sym.func.00153bd8 入口)
        ->    mov w0,#0 ; ret           检测函数恒返回 false(未越狱)
             原始字节: FF 83 07 D1 FC 6F 1C A9
             补丁字节: 00 00 80 52 C0 03 5F D6

说明: 0x153B20 是单例入口, 会把 0x153BD8 的返回值 (w0 & 1) 写入全局
      __common:0x2CD8A0, 后续所有检测项/上报逻辑都读这个缓存字节,
      因此只需打断这一个函数即可让整条越狱检测链路失效。
"""
import argparse
import struct
import sys

PATCHES_ARM64 = [
    # (vaddr/file offset, expected original bytes, patched bytes, note)
    (0x153BD8,
     bytes.fromhex("ff8307d1fc6f1ca9"),
     bytes.fromhex("00008052c0035fd6"),
     "sym.func.00153bd8 -> return 0 (jailbreak check disabled)"),
]

MAGIC32 = 0xCAFEBABE
MAGIC64 = 0xCAFEBABF
CPU_ARM64 = 0x0100000C


def apply(blob: bytes, off: int, expect: bytes, patch: bytes, name: str) -> bytes:
    if blob[off:off + len(expect)] != expect:
        raise SystemExit(
            f"[!] {name}: 偏移 0x{off:x} 处字节不匹配\n"
            f"    期望 {expect.hex()} 实际 {blob[off:off+len(expect)].hex()}\n"
            f"    该切片可能不是同一版本, 请用 r2/hopper 重新定位。")
    b = bytearray(blob)
    b[off:off + len(patch)] = patch
    print(f"[+] {name}: 0x{off:x} {expect.hex()} -> {patch.hex()}")
    return bytes(b)


def patch_thin(data: bytes, label: str) -> bytes:
    for off, e, p, note in PATCHES_ARM64:
        data = apply(data, off, e, p, f"{label} {note}")
    return data


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("input")
    ap.add_argument("-o", "--output")
    args = ap.parse_args()

    raw = open(args.input, "rb").read()
    out = args.output or (args.input.rstrip("/").split("/")[-1] + ".patched")

    magic = struct.unpack(">I", raw[:4])[0]
    if magic in (MAGIC32, MAGIC64):
        n = struct.unpack(">I", raw[4:8])[0]
        hdr_len = 8 + n * (32 if magic == MAGIC64 else 20)
        entries, cur = [], 8
        for _ in range(n):
            if magic == MAGIC64:
                cput, sub, off, size, align, _r = struct.unpack(">iiQQII", raw[cur:cur + 32])
                cur += 32
            else:
                cput, sub, off, size, align = struct.unpack(">iiIII", raw[cur:cur + 20])
                cur += 20
            entries.append([cput, sub, off, size, align])
        print(f"[*] FAT: {n} slices, header 0x{hdr_len:x}")
        sl = [raw[e[2]:e[2] + e[3]] for e in entries]
        for i, e in enumerate(entries):
            if (e[0] & 0xFFFFFFFF) == CPU_ARM64:
                sl[i] = patch_thin(sl[i], f"slice{i}(arm64)")
            else:
                print(f"[*] slice{i} cputype=0x{e[0] & 0xFFFFFFFF:x} 跳过(仅 arm64 生效)")
        # 重新打包 FAT (页对齐 0x4000)
        offs, total = [], hdr_len
        for e, s in zip(entries, sl):
            total = (total + 0x3FFF) & ~0x3FFF
            offs.append(total)
            total += len(s)
        buf = bytearray(total)
        struct.pack_into(">II", buf, 0, magic, n)
        cur = 8
        for e, off, s in zip(entries, offs, sl):
            if magic == MAGIC64:
                struct.pack_into(">iiQQII", buf, cur, e[0], e[1], off, len(s), e[4], 0)
                cur += 32
            else:
                struct.pack_into(">iiIII", buf, cur, e[0], e[1], off, len(s), e[4])
                cur += 20
            buf[off:off + len(s)] = s
        open(out, "wb").write(bytes(buf))
    else:
        data = patch_thin(raw, "thin")
        open(out, "wb").write(data)

    print(f"[+] 输出: {out}")
    print("[!] 别忘了重新签名: ldid -S " + out + "  (或 codesign -f -s - " + out + ")")


if __name__ == "__main__":
    main()