#!/usr/bin/env python3
"""Векторы adler32 для aarch64-харнесса: build/vectors_adler32.inc.

Семантика контракта (как в x86-64 ядре и драйвере основного проекта):
  adler32_update(adler, ptr, start, end) накапливает adler по диапазону
  [start, end) — a в младших 16 битах, b в старших; стартовое значение
  произвольное (в том числе «продолжение» после предыдущего вызова).
Ожидание для сегмента s: zlib.adler32(s, init); вторая независимая модель
(по определению, без блоков) сверяется с zlib и с ним же должна совпасть.
"""
import argparse
import pathlib
import random
import zlib

NMAX = 5552          # блок zlib: гарантия 255*n*(n+1)/2 + (n+1)*(65521-1) < 2^32
BASE = 65521
MASK = 0xFFFFFFFF


def adler_model(chunk, init=1):
    """Адлер по определению, без разбиения на блоки: вторая модель.

    a = (a0 + сумма байт) mod BASE;
    b = (b0 + n*a0 + сумма (n-i)*x[i]) mod BASE.
    """
    count = len(chunk)
    low = init & 0xFFFF
    high = (init >> 16) & 0xFFFF
    a = (low + sum(chunk)) % BASE
    weighted = sum((count - index) * byte for index, byte in enumerate(chunk))
    b = (high + count * low + weighted) % BASE
    return (a | (b << 16)) & MASK


def emit_bytes(lines, label, data):
    lines.append(label + ":")
    if not data:
        lines.append("    .byte 0")
        return
    for offset in range(0, len(data), 16):
        chunk = data[offset:offset + 16]
        lines.append("    .byte " + ", ".join("0x%02X" % byte for byte in chunk))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", default="build/vectors_adler32.inc")
    args = parser.parse_args()

    random.seed(36)
    pat = bytes(random.randrange(256) for _ in range(4 * NMAX))
    ff = b"\xff" * (4 * NMAX)
    txt = b"the quick brown fox jumps over the lazy dog\n" * 200
    blobs = {"pat": pat, "ff": ff, "txt": txt}

    cases = []

    def add(name, kind, start, end, init):
        data = blobs[kind]
        init &= MASK
        if start >= end:
            # Пустой и обратный диапазон: ядро (и x86-64 оригинал) возвращает
            # adler без изменений и без приведения по модулю. zlib.adler32 на
            # пустых данных делит половины на 65521 (у CPython это видно на
            # 0xFFFF0000 -> 0x000E0000), поэтому эталон здесь — сам вход.
            cases.append((name, kind, start, end, init, init))
            return
        segment = data[start:end]
        expected = zlib.adler32(segment, init) & MASK
        model = adler_model(segment, init)
        if model != expected:
            raise SystemExit("adler: модель 0x%08X != zlib 0x%08X на %s"
                             % (model, expected, name))
        cases.append((name, kind, start, end, init, expected))

    # границы и пустые диапазоны
    add("empty", "pat", 0, 0, 1)
    add("empty_mid", "pat", 5, 5, 0x00010001)
    add("reverse", "pat", 10, 5, 0x12345678)
    add("b_only", "pat", 0, 0, 0xFFFF0000)
    add("init_max", "pat", 0, 64, 0xFFFFFFFF)
    add("init_big", "pat", 0, 64, 0xFFFF0000)
    add("init_big_ff", "ff", 0, NMAX, 0xFFFF0001)
    # короткие длины
    for size in (1, 2, 3, 55, 56, 63, 64, 65, 119, 120, 255, 256):
        add("len%d" % size, "pat", 0, size, 1)
    add("len256_ff", "ff", 0, 256, 1)
    # поддиапазоны
    add("sub_start", "pat", 7, 23, 1)
    add("sub_start_ff", "ff", 3, 19, 0x00020003)
    # границы блока NMAX = 5552
    add("nmax_m1", "pat", 0, NMAX - 1, 1)
    add("nmax_ff", "ff", 0, NMAX, 1)
    add("nmax_p1", "pat", 0, NMAX + 1, 1)
    add("nmax_shift", "pat", 1, NMAX + 1, 1)
    add("nmax_cross", "pat", NMAX - 1, NMAX + 1, 1)
    # два и больше блоков
    add("blocks2", "ff", 0, 2 * NMAX, 1)
    add("blocks2_p1", "pat", 0, 2 * NMAX + 1, 1)
    add("blocks2_own", "ff", 0, 2 * NMAX, 0x00010001)
    add("blocks3", "pat", 0, 3 * NMAX, 1)
    add("blocks4", "pat", 0, 4 * NMAX, 1)
    add("blocks4_ff", "ff", 0, 4 * NMAX, 1)
    # текст и случайные длинные диапазоны
    add("text", "txt", 0, len(txt), 1)
    add("text_mid", "txt", 123, len(txt) - 7, 1)
    add("long_tail", "pat", 12345, 4 * NMAX - 1, 1)
    # цепочки: продолжение после предыдущего вызова
    half = len(txt) // 2
    add("chain1", "txt", 0, half, 1)
    add("chain2", "txt", half, len(txt), zlib.adler32(txt[:half]) & MASK)
    add("chain1_ff", "ff", 0, NMAX, 1)
    add("chain2_ff", "ff", NMAX, 2 * NMAX, zlib.adler32(ff[:NMAX]) & MASK)
    add("chain_pat1", "pat", 0, NMAX, 1)
    add("chain_pat2", "pat", NMAX, 2 * NMAX, zlib.adler32(pat[:NMAX]) & MASK)
    add("chain_pat3", "pat", 2 * NMAX, 4 * NMAX,
        zlib.adler32(pat[:2 * NMAX]) & MASK)

    lines = ["    .section .rodata", "    .align 3"]
    for kind in ("pat", "ff", "txt"):
        emit_bytes(lines, "blob_" + kind, blobs[kind])
    lines.append("    .align 3")
    lines.append("vec_tab:")
    for name, kind, start, end, init, expected in cases:
        lines.append("    /* %s */" % name)
        lines.append("    .quad blob_%s, %d, %d, 0x%08X, 0x%08X"
                     % (kind, start, end, init, expected))
    lines.append("    .align 3")
    lines.append("vec_count: .quad %d" % len(cases))

    pathlib.Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    pathlib.Path(args.out).write_text("\n".join(lines) + "\n")
    print("adler32: %d случаев -> %s" % (len(cases), args.out))


if __name__ == "__main__":
    main()
