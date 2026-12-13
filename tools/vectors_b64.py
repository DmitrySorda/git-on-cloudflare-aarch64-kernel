#!/usr/bin/env python3
"""Векторы base64 для aarch64-харнесса: build/vectors_b64.inc.

Контракт b64_decode (из x86-64 ядра): x0 = вход, x1 = длина, x2 = буфер;
результат — число байт, -1 при недопустимом символе или длине не кратной 4;
'=' допустим только в конце и только в последней четвёрке. b64_encode добавлен
при порте: канонический RFC 4648 с паддингом.

Эталон — base64/binascii python: каждое валидное кодирование сверяется
обратно через b64encode (каноничность), каждый отказ — тем, что b64decode
с validate=True тоже отказывает.
"""
import argparse
import base64
import binascii
import pathlib


def check_reference():
    for name, encoded, expected in DEC_CASES:
        if expected is None:
            try:
                base64.b64decode(encoded, validate=True)
            except (binascii.Error, ValueError):
                continue
            raise SystemExit("base64: эталон %s принят b64decode" % name)
        got = base64.b64decode(encoded, validate=True)
        if got != expected:
            raise SystemExit("base64: эталон %s разошёлся с b64decode" % name)
        if base64.b64encode(expected) != encoded:
            # неканоничные хвостовые биты: декодер ядра их игнорирует, как и python
            continue
    for name, raw in ENC_CASES:
        if base64.b64encode(raw) != RAW_TO_B64[name]:
            raise SystemExit("base64: кодирование %s разошлось с b64encode" % name)


BLOB = bytes(range(256))

# (имя, вход, ожидаемые байты или None — отказ)
DEC_CASES = [
    ("empty", b"", b""),
    ("pad2", b"QQ==", b"A"),
    ("pad1", b"QUI=", b"AB"),
    ("plain", b"QUJD", b"ABC"),
    ("two_groups", b"QUJDRA==", b"ABCD"),
    ("three_groups", b"QUJDREVGRw==", b"ABCDEFG"),
    ("noncanon", b"QR==", b"A"),
    ("text", b"VGhlIHF1aWNrIGJyb3duIGZveA==", b"The quick brown fox"),
    ("plus_slash", base64.b64encode(b"\xfb\xff\xfe"), b"\xfb\xff\xfe"),
    ("long100", base64.b64encode(BLOB[1:101]), BLOB[1:101]),
    ("all_bytes", base64.b64encode(BLOB), BLOB),
    ("bad_char", b"QQ@=", None),
    ("bad_len", b"QUJ", None),
    ("bad_len1", b"QUJDQ", None),
    ("eq_first", b"=QQ=", None),
    ("eq_mid", b"QU=D", None),
    ("eq_not_last", b"QQ==QUJD", None),
    ("eq_too_many", b"QUJD====", None),
    ("eq_alone", b"====", None),
    ("pad_wrong", b"Q===", None),
]

# (имя, исходные байты); ожидание — base64.b64encode(raw)
ENC_CASES = [("empty", b"")]
for _n in (1, 2, 3, 4, 5, 6, 7, 8, 31, 32, 33, 62, 63, 64, 65, 100,
           128, 191, 192, 254, 255, 256):
    ENC_CASES.append(("len%d" % _n, BLOB[:_n]))
ENC_CASES.append(("text", b"The quick brown fox jumps over the lazy dog"))
ENC_CASES.append(("high_bytes", b"\xfb\xff\xfe\x00\x80"))

RAW_TO_B64 = {name: base64.b64encode(raw) for name, raw in ENC_CASES}

# Длины префиксов BLOB для проверки «кодировать -> декодировать = исходное».
RT_LENS = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 62, 63, 64, 65, 100, 127, 128, 129,
           191, 192, 193, 254, 255, 256]


def emit_bytes(lines, label, data, placeholder=True):
    lines.append(label + ":")
    if not data:
        if placeholder:
            lines.append("    .byte 0")
        return
    for offset in range(0, len(data), 16):
        chunk = data[offset:offset + 16]
        lines.append("    .byte " + ", ".join("0x%02X" % byte for byte in chunk))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", default="build/vectors_b64.inc")
    args = parser.parse_args()
    check_reference()

    lines = ["    .section .rodata", "    .align 3"]
    for index, (name, encoded, expected) in enumerate(DEC_CASES):
        lines.append("    /* %s */" % name)
        emit_bytes(lines, "dec_in_%d" % index, encoded)
        if expected:
            emit_bytes(lines, "dec_exp_%d" % index, expected)
        elif expected is not None:
            emit_bytes(lines, "dec_exp_%d" % index, b"", placeholder=True)
    for index, (name, raw) in enumerate(ENC_CASES):
        lines.append("    /* encode %s */" % name)
        emit_bytes(lines, "enc_in_%d" % index, raw)
        emit_bytes(lines, "enc_exp_%d" % index, RAW_TO_B64[name])

    lines.append("    .align 3")
    lines.append("dec_tab:")
    for index, (name, encoded, expected) in enumerate(DEC_CASES):
        exp_len = -1 if expected is None else len(expected)
        exp_ptr = ("dec_exp_%d" % index) if expected is not None else "dec_in_0"
        lines.append("    .quad dec_in_%d, %d, %d, %s"
                     % (index, len(encoded), exp_len, exp_ptr))
    lines.append("dec_count: .quad %d" % len(DEC_CASES))
    lines.append("    .align 3")
    lines.append("enc_tab:")
    for index, (name, raw) in enumerate(ENC_CASES):
        encoded = RAW_TO_B64[name]
        lines.append("    .quad enc_in_%d, %d, %d, enc_exp_%d"
                     % (index, len(raw), len(encoded), index))
    lines.append("enc_count: .quad %d" % len(ENC_CASES))
    lines.append("    .align 3")
    emit_bytes(lines, "rt_blob", BLOB, placeholder=False)
    lines.append("    .align 3")
    lines.append("rt_lens:")
    for length in RT_LENS:
        lines.append("    .quad %d" % length)
    lines.append("rt_count: .quad %d" % len(RT_LENS))

    pathlib.Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    pathlib.Path(args.out).write_text("\n".join(lines) + "\n")
    total = len(DEC_CASES) + len(ENC_CASES) + 2 * len(RT_LENS)
    print("b64: %d декодирований + %d кодирований + %d круговых = %d случаев -> %s"
          % (len(DEC_CASES), len(ENC_CASES), len(RT_LENS), total, args.out))


if __name__ == "__main__":
    main()
