#!/usr/bin/env python3
"""Векторы OFS-расстояния для aarch64-харнесса: build/vectors_ofsdelta.inc.

Модель — схема git для OFS_DELTA (varint с прибавлением единицы: старшая группа
первой, у всех групп кроме последней выставлен бит 0x80, между группами из
значения вычитается единица). Сверка идёт по трём независимым направлениям:

1. с моделью основного проекта (../tools/vectors.py, функция
   encode_ofs_distance) — если проект лежит рядом, байты сверяются на каждом
   случае, расхождение останавливает генерацию;
2. с реализацией git (get_delta_base / patch-delta.c): встроенный декодер
   разбирает выданные байты обратно и должен получить исходное расстояние;
3. границы схемы: 1..5 байт, стыки групп 127/128, 16383/16384, 2097151/2097152,
   максимум u32.

Кроме .inc для GNU as генерируется nasm-вариант того же набора данных — его
включает драйвер дифференциала tools/x86diff.asm, чтобы оба ядра считали
байт-в-байт одинаковые случаи.
"""
import argparse
import importlib.util
import pathlib


# --- эталонная модель ------------------------------------------------------

def ofs_distance(rel):
    """Кодирование расстояния OFS_DELTA: схема git, старшая группа первой."""
    value = rel & 0xFFFFFFFF
    if value == 0:
        return bytes([0])
    groups = []
    while True:
        groups.append(value & 0x7F)
        value >>= 7
        if value == 0:
            break
        value -= 1
    out = bytearray()
    for index in range(len(groups) - 1, -1, -1):
        byte = groups[index]
        if index != 0:
            byte |= 0x80
        out.append(byte)
    return bytes(out)


def ofs_decode(data):
    """Декодер git (get_delta_base для OFS_DELTA) — обратная проверка модели."""
    if not data:
        raise ValueError("пустое расстояние")
    first = data[0]
    value = first & 0x7F
    pos = 1
    byte = first
    while byte & 0x80:
        if pos >= len(data):
            raise ValueError("число обрезано")
        byte = data[pos]
        pos += 1
        value = ((value + 1) << 7) | (byte & 0x7F)
    return value, pos


# --- сверка с моделью основного проекта -----------------------------------

def load_project_model(x86dir):
    path = pathlib.Path(x86dir) / "tools" / "vectors.py"
    if not path.is_file():
        return None
    spec = importlib.util.spec_from_file_location("minigit_x86_vectors", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def cross_check(model, cases):
    if model is None:
        print("сверка с основным проектом: SKIP (нет ../tools/vectors.py)")
        return
    if not hasattr(model, "encode_ofs_distance"):
        print("сверка с основным проектом: SKIP (нет encode_ofs_distance)")
        return
    for name, rel, expected in cases:
        other = model.encode_ofs_distance(rel)
        if other != expected:
            raise SystemExit("ofs %s: %s, а модель основного проекта даёт %s"
                             % (name, expected.hex(), other.hex()))
    print("сверка с основным проектом: OK (%d случаев)" % len(cases))


# --- набор случаев --------------------------------------------------------

REL_CASES = [
    ("zero", 0),
    ("one", 1),
    ("two", 2),
    ("max_single", 127),
    ("first_two", 128),
    ("two_plus", 129),
    ("byte_max", 255),
    ("byte_max1", 256),
    ("three_single", 16383),
    ("first_three", 16384),
    ("three_plus", 16385),
    ("offs_16511", 16511),
    ("offs_16512", 16512),
    ("low16", 0xFFFF),
    ("low16_1", 0x10000),
    ("three_full", 0xFFFFFF),
    ("four_single", 0x1FFFFF),
    ("first_four", 0x200000),
    ("mid", 0x7FFFFF),
    ("pow28", 1 << 28),
    ("pow28m1", (1 << 28) - 1),
    ("u32_mid", 0x80000000),
    ("u32_max", 0xFFFFFFFF),
]


def build_cases():
    cases = []
    for name, rel in REL_CASES:
        encoded = ofs_distance(rel)
        if len(encoded) > 5:
            raise SystemExit("ofs %s: %d байт, а буфер ядра — 5" % (name, len(encoded)))
        decoded, used = ofs_decode(encoded)
        if decoded != (rel & 0xFFFFFFFF) or used != len(encoded):
            raise SystemExit("ofs %s: встроенный декодер вернул %d на %d байтах"
                             % (name, decoded, used))
        cases.append((name, rel, encoded))
    return cases


# --- выгрузка -------------------------------------------------------------

def emit_gas(lines, label, data):
    lines.append(label + ":")
    if not data:
        lines.append("    .byte 0")
        return
    for offset in range(0, len(data), 16):
        chunk = data[offset:offset + 16]
        lines.append("    .byte " + ", ".join("0x%02X" % byte for byte in chunk))


def emit_nasm(lines, label, data):
    lines.append(label + ":")
    if not data:
        lines.append("    db 0")
        return
    for offset in range(0, len(data), 16):
        chunk = data[offset:offset + 16]
        lines.append("    db " + ", ".join("0x%02X" % byte for byte in chunk))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", default="build/vectors_ofsdelta.inc")
    parser.add_argument("--out-nasm", default="build/vectors_ofsdelta_nasm.inc")
    parser.add_argument("--x86dir", default="..")
    args = parser.parse_args()

    cases = build_cases()
    cross_check(load_project_model(args.x86dir), cases)

    gas = ["    // СГЕНЕРИРОВАНО tools/vectors_ofsdelta.py — не редактировать",
           "    .section .rodata", "    .align 3"]
    nasm = ["; СГЕНЕРИРОВАНО tools/vectors_ofsdelta.py — не редактировать",
            "section .rodata align=8"]
    for index, (name, rel, encoded) in enumerate(cases):
        gas.append("    // %s" % name)
        emit_gas(gas, "ofs_exp_%d" % index, encoded)
        nasm.append("; %s" % name)
        emit_nasm(nasm, "ofs_exp_%d" % index, encoded)
    gas.append("    .align 3")
    gas.append("ofs_tab:")
    nasm.append("align 8")
    nasm.append("ofs_tab:")
    for index, (name, rel, encoded) in enumerate(cases):
        gas.append("    .quad %d, %d, ofs_exp_%d" % (rel, len(encoded), index))
        nasm.append("    dq %d, %d, ofs_exp_%d" % (rel, len(encoded), index))
    gas.append("ofs_count: .quad %d" % len(cases))
    nasm.append("ofs_count: dq %d" % len(cases))

    pathlib.Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    pathlib.Path(args.out).write_text("\n".join(gas) + "\n")
    pathlib.Path(args.out_nasm).write_text("\n".join(nasm) + "\n")
    print("ofsdelta: %d случаев -> %s, %s" % (len(cases), args.out, args.out_nasm))


if __name__ == "__main__":
    main()
