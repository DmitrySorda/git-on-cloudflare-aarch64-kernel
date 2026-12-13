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


def x86_db_table(path, label):
    """Байты, собранные из «db a, b, c» и «times N db V» после метки label."""
    text = pathlib.Path(path).read_text(encoding="utf-8")
    if ("\n" + label + ":") not in text:
        raise SystemExit("%s: метка %s не найдена" % (path, label))
    block = text.split("\n" + label + ":")[1]
    out = bytearray()
    started = False
    for line in block.splitlines():
        raw = line.split(";")[0].strip()
        if not raw:
            continue
        if raw.startswith("times"):
            match = re.match(r"times\s+(\d+)\s+db\s+(-?\d+)", raw)
            if not match:
                raise SystemExit("%s: не разобрано «%s»" % (label, raw))
            out += bytes([int(match.group(2)) & 0xFF]) * int(match.group(1))
            started = True
            continue
        if raw.startswith("db"):
            values = [int(item.strip()) for item in raw[2:].split(",") if item.strip()]
            out += bytes(values)
            started = True
            continue
        if started:
            break
    return bytes(out)


def x86_objmodel_rodata(path):
    """obj_hdr_* и hex_digits из objmodel.asm: строки в db \"...\"."""
    text = pathlib.Path(path).read_text(encoding="utf-8")
    out = bytearray()
    for label in ("obj_hdr_commit", "obj_hdr_tree", "obj_hdr_blob", "obj_hdr_tag",
                  "hex_digits"):
        block = text.split("\n" + label + ":")[1]
        for line in block.splitlines():
            raw = line.split(";")[0].strip()
            if not raw:
                continue
            values = re.findall(r'"([^"]*)"', raw)
            if not values:
                raise SystemExit("%s: за меткой нет строки db" % label)
            out += values[0].encode()
            break
    return bytes(out)


def x86_pack_constants(path):
    """Константы формата пака, зашитые в код src/pack.asm."""
    text = pathlib.Path(path).read_text(encoding="utf-8")
    magic_text = re.search(r"mov\s+dword \[rsi\],\s*'([A-Za-z]{4})'", text)
    version = re.search(r"mov\s+dword \[rsi \+ 4\],\s*(0x[0-9A-Fa-f]+)", text)
    header = re.search(r"pack_header:.*?mov\s+eax,\s+(\d+)", text, re.S)
    shift = re.search(r"pack_obj_header:.*?shl\s+eax,\s+(\d+)", text, re.S)
    delta = re.search(r"pack_entry_delta:.*?mov\s+edi,\s+(\d+)", text, re.S)
    if not (magic_text and version and header and shift and delta):
        raise SystemExit("pack.asm: не все константы найдены")
    return [int.from_bytes(magic_text.group(1).encode(), "little"),
            int(version.group(1), 16), int(header.group(1)), int(shift.group(1)),
            int(delta.group(1))]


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

        # --- ссылки: таблицы разрядов имён, hex и пробелов ---
        # ref_disp/ref_hex/ref_space целиком живут в .rodata: сверяем и текст
        # refs.asm, и побайтово .rodata собранного x86-64 объекта.
        x86_refs = x86dir / "src" / "refs.asm"
        disp = x86_db_table(x86_refs, "ref_disp")
        hexes = x86_db_table(x86_refs, "ref_hex")
        spaces = x86_db_table(x86_refs, "ref_space")
        if (len(disp), len(hexes), len(spaces)) != (256, 256, 256):
            raise SystemExit("refs.asm: таблицы разобраны неверно %s"
                             % ((len(disp), len(hexes), len(spaces)),))
        a64_rodata = dump_rodata(args.objcopy, objdir / "refs.o", workdir)
        ok &= check("refs ref_disp[256]", a64_rodata[:256], disp)
        ok &= check("refs ref_hex[256]", a64_rodata[256:512], hexes)
        ok &= check("refs ref_space[256]", a64_rodata[512:768], spaces)
        x86_rodata = elf_rodata(x86objdir / "refs.o")
        ok &= check("refs .rodata x86-64", x86_rodata[:768],
                    disp + hexes + spaces)

        # --- объектная модель: строки типов и hex-цифры ---
        expected = x86_objmodel_rodata(x86dir / "src" / "objmodel.asm")
        if len(expected) != 37:
            raise SystemExit("objmodel.asm: разобрано %d байт вместо 37"
                             % len(expected))
        a64_rodata = dump_rodata(args.objcopy, objdir / "objmodel.o", workdir)
        ok &= check("objmodel .rodata", a64_rodata[:len(expected)], expected)
        x86_rodata = elf_rodata(x86objdir / "objmodel.o")
        ok &= check("objmodel .rodata x86-64", x86_rodata[:len(expected)],
                    expected)


        # --- packread: константы формата (магия и порог длины пака) ---
        text = (x86dir / "src" / "packread.asm").read_text(encoding="utf-8")
        magic = re.search(r"cmp\s+dword\s+\[rdi\],\s*'([A-Za-z]{4})'", text)
        least = re.search(r"pack_read_header:\s*\n\s*cmp\s+rsi,\s*(\d+)", text)
        if not (magic and least):
            raise SystemExit("packread.asm: константы не найдены")
        expected_words = [int.from_bytes(magic.group(1).encode(), "little"),
                          int(least.group(1))]
        a64_rodata = dump_rodata(args.objcopy, objdir / "packread.o", workdir)
        words_packread = [
            int.from_bytes(a64_rodata[4 * index:4 * index + 4], "little")
            for index in range(len(expected_words))
        ]
        ok &= check("packread константы", words_packread, expected_words)

        # --- odb: таблица разрядов, ключевые слова тега, раскладка .idx ---
        x86_odb = x86dir / "src" / "odb.asm"
        hexes = x86_db_table(x86_odb, "odb_hex_tab")
        if len(hexes) != 256:
            raise SystemExit("odb.asm: odb_hex_tab разобран неверно (%d)"
                             % len(hexes))
        text = x86_odb.read_text(encoding="utf-8")
        keywords = b""
        for label in ("odb_tagk_object", "odb_tagk_type"):
            block_text = text.split("\n" + label + ":")[1]
            first = block_text.splitlines()[0]
            value = re.search(r'"([^"]*)"', first)
            if not value:
                raise SystemExit("odb.asm: за %s нет строки db" % label)
            keywords += value.group(1).encode()
        a64_rodata = dump_rodata(args.objcopy, objdir / "odb.o", workdir)
        ok &= check("odb odb_hex_tab[256]", a64_rodata[:256], hexes)
        ok &= check("odb ключевые слова тега", a64_rodata[256:256 + len(keywords)],
                    keywords)
        x86_rodata = elf_rodata(x86objdir / "odb.o")
        ok &= check("odb .rodata x86-64", x86_rodata[:256 + len(keywords)],
                    hexes + keywords)
        defines = dict(re.findall(r"^%define\s+(GITIDX_\w+)\s+(\d+)", text,
                                  re.M))
        wanted = ("GITIDX_HEAD", "GITIDX_TRAIL", "GITIDX_NAMES", "GITIDX_REC")
        if any(name not in defines for name in wanted):
            raise SystemExit("odb.asm: не все %s найдены" % (wanted,))
        consts_at = 256 + len(keywords)
        consts_at = (consts_at + 7) & ~7        # .align 8 перед odb_consts
        words_odb = [
            int.from_bytes(a64_rodata[consts_at + 4 * index:
                                      consts_at + 4 * index + 4], "little")
            for index in range(len(wanted))
        ]
        ok &= check("odb константы .idx", words_odb,
                    [int(defines[name]) for name in wanted])

        # --- history: имена дней недели и месяцев ---
        text = (x86dir / "src" / "history.asm").read_text(encoding="utf-8")
        names = b""
        for label in ("ic_weekdays", "ic_months"):
            block_text = text.split("\n" + label + ":")[1]
            first = block_text.splitlines()[0]
            value = re.search(r'"([^"]*)"', first)
            if not value:
                raise SystemExit("history.asm: за %s нет строки db" % label)
            names += value.group(1).encode()
        if len(names) != 57:
            raise SystemExit("history.asm: разобрано %d байт вместо 57"
                             % len(names))
        a64_rodata = dump_rodata(args.objcopy, objdir / "history.o", workdir)
        ok &= check("history имена дат", a64_rodata[:len(names)], names)
        x86_rodata = elf_rodata(x86objdir / "history.o")
        ok &= check("history .rodata x86-64", x86_rodata[:len(names)], names)

        # --- пак: константы формата ---
        expected_words = x86_pack_constants(x86dir / "src" / "pack.asm")
        a64_rodata = dump_rodata(args.objcopy, objdir / "pack.o", workdir)
        words_pack = [
            int.from_bytes(a64_rodata[4 * index:4 * index + 4], "little")
            for index in range(len(expected_words))
        ]
        ok &= check("pack константы", words_pack, expected_words)
    if not ok:
        print("check-tables: FAIL")
        return 1
    print("check-tables: PASS — таблицы совпадают с x86-64 ядром")
    return 0


if __name__ == "__main__":
    sys.exit(main())