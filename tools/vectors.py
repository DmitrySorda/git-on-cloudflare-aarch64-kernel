#!/usr/bin/env python3
"""Генератор векторов crc32 для aarch64-харнесса: build/vectors.inc.

Семантика контракта (как в x86-64 ядре и драйвере основного проекта):
  внутреннее состояние crc начинается с 0xFFFFFFFF;
  crc32_finish(crc) = crc xor 0xFFFFFFFF — это и есть zlib.crc32(x, 0).
Поэтому для сегмента s ожидание: final = zlib.crc32(s, ~crc0).
"""
import argparse, pathlib, random, zlib

MASK = 0xFFFFFFFF

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default="build/vectors.inc")
    a = ap.parse_args()
    random.seed(36)
    blob = bytes(random.randrange(256) for _ in range(1000))
    text = b"the quick brown fox jumps over the lazy dog\n" * 40
    cases = []
    cases.append(("empty", b"", 0, 0, MASK))
    for n in (1, 2, 3, 55, 56, 63, 64, 65, 119, 120, 1000):
        cases.append(("len%d" % n, blob[:n], 0, n, MASK))
    cases.append(("range100_900", blob, 100, 900, MASK))
    cases.append(("text", text, 0, len(text), MASK))
    half = len(text) // 2
    cases.append(("chain1", text, 0, half, MASK))
    first_final = zlib.crc32(text[:half], 0) & MASK
    cases.append(("chain2", text, half, len(text), (~first_final) & MASK))

    out = ["    .section .rodata", "    .align 3"]
    recs = []
    for i, (label, data, start, end, crc0) in enumerate(cases):
        out.append("/* %s */" % label)
        out.append("v%d: .byte %s" % (i, ",".join(str(b) for b in data) if data else "0"))
        seg = data[start:end]
        final = zlib.crc32(seg, (~crc0) & MASK) & MASK
        internal = (~final) & MASK
        recs.append((i, start, end, crc0, internal, final))
    out.append("    .align 3")
    out.append("vec_tab:")
    for i, start, end, crc0, internal, final in recs:
        out.append("    .quad v%d, %d, %d, 0x%08x" % (i, start, end, crc0))
        out.append("    .word 0x%08x, 0x%08x" % (internal, final))
        out.append("    .quad 0, 0, 0")
    out.append("    .align 3")
    out.append("vec_count: .quad %d" % len(cases))
    pathlib.Path(a.out).parent.mkdir(parents=True, exist_ok=True)
    pathlib.Path(a.out).write_text("\n".join(out) + "\n")
    print("vectors: %d случаев -> %s" % (len(cases), a.out))

if __name__ == "__main__":
    main()
