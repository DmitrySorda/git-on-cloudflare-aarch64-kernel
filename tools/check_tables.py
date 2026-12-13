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


def elf_rodata(path):
    """Читает .rodata прямо из ELF (без внешних утилит) — для объектов x86-64."""
    blob = pathlib.Path(path).read_bytes()
    if blob[:4] != b"\x7fELF":
        raise SystemExit("%s: не ELF" % path)
    is64 = blob[4] == 2
    little = blob[5] == 1
    if not (is64 and little):
        raise SystemExit("%s: ожидается ELF64 little-endian" % path)
    shoff = int.from_bytes(blob[0x28:0x30], "little")
    shentsize = int.from_bytes(blob[0x3A:0x3C], "little")
    shnum = int.from_bytes(blob[0x3C:0x3E], "little")
    shstrndx = int.from_bytes(blob[0x3E:0x40], "little")
    if shnum == 0 or shoff == 0:
        raise SystemExit("%s: пустая таблица секций" % path)
    # имена секций
    strtab_base = shoff + shstrndx * shentsize
    strtab_off = int.from_bytes(blob[strtab_base + 0x18:strtab_base + 0x20], "little")
    strtab_size = int.from_bytes(blob[strtab_base + 0x20:strtab_base + 0x28], "little")
    names = blob[strtab_off:strtab_off + strtab_size]
    for index in range(shnum):
        entry = blob[shoff + index * shentsize:shoff + (index + 1) * shentsize]
        name_off = int.from_bytes(entry[0:4], "little")
        offset = int.from_bytes(entry[0x18:0x20], "little")
        size = int.from_bytes(entry[0x20:0x28], "little")
        end = names.find(b"\0", name_off)
        name = names[name_off:end].decode("ascii", "replace")
        if name == ".rodata":
            return blob[offset:offset + size]
    raise SystemExit("%s: нет секции .rodata" % path)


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


def x86_huff_cl_order(path):
    """cl_order из huff.asm: байты после «cl_order: db»."""
    text = pathlib.Path(path).read_text(encoding="utf-8")
    block = text.split("cl_order:")[1]
    first = block.split("\n", 1)[0]
    first = first.replace("db", "").strip()
    values = [int(item.strip()) for item in first.split(",") if item.strip()]
    return bytes(values)


def x86_huff_defines(path):
    """%define из huff.asm: число символов, предел бит и т.п."""
    text = pathlib.Path(path).read_text(encoding="utf-8")
    defines = {}
    for match in re.finditer(r"^\s*%define\s+(\w+)\s+([0-9]+)\b", text, re.M):
        defines[match.group(1)] = int(match.group(2))
    return defines


def x86_deflate_tables(path):
    """len_base/len_extra/dist_base/dist_extra из src/deflate.asm."""
    text = pathlib.Path(path).read_text(encoding="utf-8")

    def numbers(label):
        block = text.split(label + ":")[1].split("\n", 1)[0]
        block = block.split(";")[0]
        return [int(item, 0) for item in re.findall(r"[-0-9]+", block)]

    return (numbers("len_base"), numbers("len_extra"), numbers("dist_base"),
            numbers("dist_extra"))


def x86_inflate_cl_order(path):
    """inf_cl_order из src/inflate.asm: строка «db ...» после метки."""
    text = pathlib.Path(path).read_text(encoding="utf-8")
    rest = text.split("\ninf_cl_order:", 1)[1]
    for line in rest.splitlines():
        line = line.split(";")[0].strip()
        if line.startswith("db"):
            values = line[2:].strip()
            return bytes(int(item.strip())
                         for item in values.split(",") if item.strip())
    raise SystemExit("inflate.asm: за inf_cl_order нет строки db")


def x86_delta_equ(path):
    """DELTA_* equ из delta.asm: разбираются только числовые значения."""
    text = pathlib.Path(path).read_text(encoding="utf-8")
    values = {}
    # у equ в delta.asm бывают хвостовые комментарии — берём только число
    for match in re.finditer(r"^\s*(\w+)\s+equ\s+(0x[0-9A-Fa-f]+|[0-9]+)\b", text, re.M):
        values[match.group(1)] = int(match.group(2), 0)
    return values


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
    parser.add_argument("--x86objdir", default="build/x86",
                        help="каталог с x86-64 объектами (nasm -f elf64)")
    args = parser.parse_args()
    objdir = pathlib.Path(args.objdir)
    x86dir = pathlib.Path(args.x86dir)
    x86objdir = pathlib.Path(args.x86objdir)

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

        # --- Хаффман: таблица длин кодов и размеры алфавитов ---
        # huff_cl_order — это таблица, которая целиком живёт в .rodata; сверяем
        # и с текстом huff.asm, и побайтово с .rodata собранного x86-64 объекта.
        cl_order = x86_huff_cl_order(x86dir / "src" / "huff.asm")
        if len(cl_order) != 19:
            raise SystemExit("huff.asm: в cl_order %d байт" % len(cl_order))
        defines = x86_huff_defines(x86dir / "src" / "huff.asm")
        needed = ("LIT_N", "DIST_N", "CLC_N", "MAX_BITS", "CLC_BITS")
        if any(name not in defines for name in needed):
            raise SystemExit("huff.asm: не все %s найдены" % (needed,))
        a64_rodata = dump_rodata(args.objcopy, objdir / "huff.o", workdir)
        ok &= check("huff cl_order[19]", a64_rodata[:19], cl_order)
        words_huff = [
            int.from_bytes(a64_rodata[19 + 4 * index:23 + 4 * index], "little")
            for index in range(len(needed))
        ]
        ok &= check("huff алфавиты/биты", words_huff,
                    [defines[name] for name in needed])
        x86_rodata = elf_rodata(x86objdir / "huff.o")
        ok &= check("huff .rodata x86-64", x86_rodata[:19], cl_order)

        # --- дельта: DELTA_MAX_BASE/MIN_MATCH/DEPTH/HASH_MUL и производные ---
        equ = x86_delta_equ(x86dir / "src" / "delta.asm")
        wanted = ("DELTA_MAX_BASE", "DELTA_MIN_MATCH", "DELTA_DEPTH",
                  "DELTA_HASH_MUL", "DELTA_GEN_BITS")
        if any(name not in equ for name in wanted):
            raise SystemExit("delta.asm: не все %s найдены" % (wanted,))
        a64_rodata = dump_rodata(args.objcopy, objdir / "delta.o", workdir)
        words_delta = [
            int.from_bytes(a64_rodata[4 * index:4 * index + 4], "little")
            for index in range(len(wanted) + 2)
        ]
        ok &= check("delta equ", words_delta[:len(wanted)],
                    [equ[name] for name in wanted])
        mask = (1 << equ["DELTA_GEN_BITS"]) - 1
        limit = 1 << (32 - equ["DELTA_GEN_BITS"])
        ok &= check("delta маска/предел поколений", words_delta[len(wanted):],
                    [mask, limit])

        # --- deflate: таблицы длин/расстояний и константы сжатия ---
        len_base, len_extra, dist_base, dist_extra = x86_deflate_tables(
            x86dir / "src" / "deflate.asm")
        if (len(len_base), len(len_extra), len(dist_base), len(dist_extra)) != \
                (29, 29, 30, 30):
            raise SystemExit("deflate.asm: таблицы разобраны неверно %s"
                             % ((len(len_base), len(len_extra),
                                 len(dist_base), len(dist_extra)),))
        expected = bytearray()
        for value in len_base:
            expected += value.to_bytes(2, "little")
        expected += bytes(len_extra)
        for value in dist_base:
            expected += value.to_bytes(4, "little")
        expected += bytes(dist_extra)
        a64_rodata = dump_rodata(args.objcopy, objdir / "deflate.o", workdir)
        x86_rodata = elf_rodata(x86objdir / "deflate.o")
        ok &= check("deflate .rodata x86-64", x86_rodata[:len(expected)],
                    bytes(expected))
        ok &= check("deflate таблицы байт в байт", a64_rodata[:len(expected)],
                    bytes(expected))
        consts_at = (len(expected) + 3) & ~3   # .align 4 перед defl_consts
        words_consts = [
            int.from_bytes(a64_rodata[consts_at + 4 * index:
                                      consts_at + 4 * index + 4], "little")
            for index in range(8)
        ]
        defl_defines = x86_huff_defines(x86dir / "src" / "deflate.asm")
        wanted_defl = ("CHAIN_MAX", "LAZY_MAX", "WINDOW")
        if any(name not in defl_defines for name in wanted_defl):
            raise SystemExit("deflate.asm: не все %s найдены" % (wanted_defl,))
        huff_defines = x86_huff_defines(x86dir / "src" / "huff.asm")
        ok &= check("deflate константы сжатия", words_consts,
                    [defl_defines["CHAIN_MAX"], defl_defines["LAZY_MAX"],
                     defl_defines["WINDOW"], huff_defines["TOK_MAX"],
                     huff_defines["LIT_N"], huff_defines["DIST_N"],
                     huff_defines["MAX_BITS"], huff_defines["CLC_BITS"]])

        # --- inflate: порядок полей алфавита кодов длин ---
        inf_order = x86_inflate_cl_order(x86dir / "src" / "inflate.asm")
        if len(inf_order) != 19:
            raise SystemExit("inflate.asm: в inf_cl_order %d байт"
                             % len(inf_order))
        a64_rodata = dump_rodata(args.objcopy, objdir / "inflate.o", workdir)
        ok &= check("inflate cl_order[19]", a64_rodata[:19], inf_order)
        x86_rodata = elf_rodata(x86objdir / "inflate.o")
        ok &= check("inflate .rodata x86-64", x86_rodata[:19], inf_order)

    if not ok:
        print("check-tables: FAIL")
        return 1
    print("check-tables: PASS — таблицы совпадают с x86-64 ядром")
    return 0


if __name__ == "__main__":
    sys.exit(main())