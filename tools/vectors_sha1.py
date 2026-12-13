#!/usr/bin/env python3
"""Векторы sha1 для aarch64-харнесса: build/vectors_sha1.inc.

Контракт (как в x86-64 ядре): sha1(x0 = данные, x1 = длина, x2 = буфер) —
дайджест big-endian, порядок байт как у hashlib.sha1().digest(). Эталон —
hashlib, плюс известные опубликованные векторы (ниже) — если hashlib с ними
не совпал, генерация останавливается.
"""
import argparse
import hashlib
import pathlib
import random

# Опубликованные эталоны: пустая строка, "abc" и 56-байтная строка FIPS/RFC.
KNOWN = [
    (b"", "da39a3ee5e6b4b0d3255bfef95601890afd80709"),
    (b"abc", "a9993e364706816aba3e25717850c26c9cd0d89d"),
    (b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
     "84983e441c3bd26ebaae4aa1f95129e5e54670f1"),
]


def check_reference():
    for data, expected in KNOWN:
        got = hashlib.sha1(data).hexdigest()
        if got != expected:
            raise SystemExit("sha1: hashlib не совпал с эталоном на %r" % (data,))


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
    parser.add_argument("--out", default="build/vectors_sha1.inc")
    args = parser.parse_args()
    check_reference()

    random.seed(64)
    blob = bytes(random.randrange(256) for _ in range(8192))
    text = b"The quick brown fox jumps over the lazy dog"

    cases = []

    def add(name, data):
        cases.append((name, data))

    add("empty", b"")
    add("abc", b"abc")
    for size in (1, 2, 3, 55, 56, 57, 63, 64, 65, 119, 120, 127, 128, 129):
        add("a%d" % size, b"a" * size)
    for size in (55, 56, 63, 64, 65, 120, 128):
        add("blob%d" % size, blob[:size])
    add("fips56", b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq")
    add("fox", text)
    add("a1000", b"a" * 1000)
    add("blob1000", blob[:1000])
    add("blob4096", blob[:4096])
    add("blob8192", blob)
    add("text_long", text * 100)
    add("random_odd", blob[1:5553])
    add("random_tail", blob[1000:])
    add("concat", b"one" + b"two")

    lines = ["    .section .rodata", "    .align 3"]
    for index, (name, data) in enumerate(cases):
        lines.append("    /* %s */" % name)
        emit_bytes(lines, "v%d" % index, data)
    lines.append("    .align 3")
    lines.append("vec_tab:")
    for index, (name, data) in enumerate(cases):
        digest = hashlib.sha1(data).digest()
        lines.append("    .quad v%d, %d" % (index, len(data)))
        lines.append("    .byte " + ", ".join("0x%02X" % byte for byte in digest))
        lines.append("    .byte " + ", ".join(["0"] * 4))
    lines.append("    .align 3")
    lines.append("vec_count: .quad %d" % len(cases))

    pathlib.Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    pathlib.Path(args.out).write_text("\n".join(lines) + "\n")
    print("sha1: %d случаев -> %s" % (len(cases), args.out))


if __name__ == "__main__":
    main()
