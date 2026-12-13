#!/usr/bin/env python3
"""Векторы sha256 для aarch64-харнесса: build/vectors_sha256.inc.

Контракт (как в x86-64 ядре): sha256(x0 = данные, x1 = длина, x2 = буфер) —
дайджест big-endian, порядок байт как у hashlib.sha256().digest(). Эталон —
hashlib, плюс известные опубликованные векторы (ниже) — если hashlib с ними
не совпал, генерация останавливается.
"""
import argparse
import hashlib
import pathlib
import random

# Опубликованные эталоны: пустая строка, "abc" и 56-байтная строка FIPS/RFC.
KNOWN = [
    (b"", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
    (b"abc", "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"),
    (b"abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq",
     "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"),
]


def check_reference():
    for data, expected in KNOWN:
        got = hashlib.sha256(data).hexdigest()
        if got != expected:
            raise SystemExit("sha256: hashlib не совпал с эталоном на %r" % (data,))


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
    parser.add_argument("--out", default="build/vectors_sha256.inc")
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
        digest = hashlib.sha256(data).digest()
        lines.append("    .quad v%d, %d" % (index, len(data)))
        lines.append("    .byte " + ", ".join("0x%02X" % byte for byte in digest))
        pass  # дайджест сам добирает запись до 48 байт, паддинг не нужен
    lines.append("    .align 3")
    lines.append("vec_count: .quad %d" % len(cases))

    pathlib.Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    pathlib.Path(args.out).write_text("\n".join(lines) + "\n")
    print("sha256: %d случаев -> %s" % (len(cases), args.out))


if __name__ == "__main__":
    main()
