#!/usr/bin/env python3
"""Дифференциальная сверка таблиц и констант с x86-64 ядром основного проекта.

Сравнивается не «похожесть», а байты: то, что попало в .rodata собранных
AArch64-объектов, против значений, выписанных в исходниках NASM x86-64
(sha256.asm — K и H0) и против правил таблиц, записанных в b64.asm и
crc32.asm. Ничего не пишется, только чтение.
"""
import argparse
import pathlib
import re
import subprocess
import sys
import tempfile


def dump_rodata(objcopy, obj, workdir):
    target = pathlib.Path(workdir) / (pathlib.Path(obj).stem + ".rodata")
    subprocess.run([str(objcopy), "--dump-section", ".rodata=" + str(target), str(obj)],
                   check=True, capture_output=True)
    return target.read_bytes()


def words_le(blob):
    return [int.from_bytes(blob[i:i + 4], "little") for i in range(0, len(blob), 4)]


def x86_sha256_constants(path):
    text = pathlib.Path(path).read_text(encoding="utf-8")
    k_block = text.split("sha256_k:")[1].split("sha256_iv:")[0]
    iv_block = text.split("sha256_iv:")[1].split("section .bss")[0]
    k = [int(value, 16) for value in re.findall(r"0x([0-9A-Fa-f]{8})", k_block)]
    iv = [int(value, 16) for value in re.findall(r"0x([0-9A-Fa-f]{8})", iv_block)]
    return k, iv


def x86_b64_decode_table():
    """Правила b64_tab из src/b64.asm: 0..63 sextet, 64 — '=', 0xFF — прочее."""
    table = bytearray()
    for value in range(256):
        char = chr(value)
        if "A" <= char <= "Z":
            table.append(value - ord("A"))
        elif "a" <= char <= "z":
            table.append(value - ord("a") + 26)
        elif "0" <= char <= "9":
            table.append(value - ord("0") + 52)
        elif char == "+":
            table.append(62)
        elif char == "/":
            table.append(63)
        elif char == "=":
            table.append(64)
        else:
            table.append(0xFF)
    return bytes(table)


def crc32_table():
    table = []
    for index in range(256):
        value = index
        for _ in range(8):
            value = (0xEDB88320 ^ (value >> 1)) if (value & 1) else (value >> 1)
        table.append(value)
    return table


def check(name, got, expected):
    if got == expected:
        print("  %-22s OK (%d значений)" % (name, len(expected)))
        return True
    for index, (left, right) in enumerate(zip(got, expected)):
        if left != right:
            print("  %-22s РАСХОЖДЕНИЕ на [%d]: 0x%02X != 0x%02X"
                  % (name, index, left, right))
            break
    if len(got) != len(expected):
        print("  %-22s длина %d != %d" % (name, len(got), len(expected)))
    return False


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--objdir", default="build")
    parser.add_argument("--x86dir", default="..")
    parser.add_argument("--objcopy", default="objcopy")
    args = parser.parse_args()
    objdir = pathlib.Path(args.objdir)
    x86dir = pathlib.Path(args.x86dir)

    ok = True
    with tempfile.TemporaryDirectory(prefix="tables-") as workdir:
        rodata = dump_rodata(args.objcopy, objdir / "sha256.o", workdir)
        k, iv = x86_sha256_constants(x86dir / "src" / "sha256.asm")
        if len(k) != 64 or len(iv) != 8:
            raise SystemExit("sha256.asm: разобрано K=%d, H0=%d" % (len(k), len(iv)))
        words = words_le(rodata)
        ok &= check("sha256 K[64]", words[:64], k)
        ok &= check("sha256 H0[8]", words[64:72], iv)

        rodata = dump_rodata(args.objcopy, objdir / "b64.o", workdir)
        tab = x86_b64_decode_table()
        ok &= check("b64_tab[256]", rodata[:256], tab)
        enc = bytes(ord(c) for c in
                    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")
        ok &= check("b64_enc_tab[64]", rodata[256:320], enc)

        rodata = dump_rodata(args.objcopy, objdir / "crc32.o", workdir)
        ok &= check("crc32_table[256]", words_le(rodata), crc32_table())

    if not ok:
        print("check-tables: FAIL")
        return 1
    print("check-tables: PASS — таблицы совпадают с x86-64 ядром")
    return 0


if __name__ == "__main__":
    sys.exit(main())
