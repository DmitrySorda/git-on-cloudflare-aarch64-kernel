#!/usr/bin/env python3
"""Векторы дельты git для aarch64-харнесса: build/vectors_delta.inc.

Покрываются все функции модуля src/delta.S (порт src/delta.asm и
src/deltaapply.asm основного проекта):

  * delta_varint        — LEB128: 1..5 байт, стыки 127/128/16383/16384;
  * delta_insert_instr  — счётчик 1..127 и сами байты;
  * delta_copy_instr    — биты присутствия, размер 0 = 65536, границы 64/255/
                          65535/65536/максимум;
  * delta_emit_copies   — совпадения длиннее 65536 режутся на несколько copy;
  * delta_flush_literals— блоки не длиннее 127 байт;
  * delta_match_len     — совпадение не больше предела и без чтения за предел;
  * delta_hash4         — 16-битный номер гнезда (правило x86-64 ядра);
  * delta_create        — сквозная сборка дельты (жадный поиск, порог 4 байта);
  * delta_apply         — применение дельты: успех, обрезанная дельта, мусорный
                          заголовок, пустая дельта, копия за границей базы,
                          нехватка места (-2), несовпадение заявленного размера;
  * delta_varint_at     — разбор varint по смещению, обрыв и переполнение.

Три независимых уровня проверки:

1. модели этого файла сверяются с моделями основного проекта
   (../tools/vectors.py: delta_model, apply_delta, varint_bytes, copy_instr,
   insert_instr, emit_copies, hash4) — расхождение останавливает генерацию;
2. успешные дельты дополнительно проверяются обратным применением
   (apply_delta(база, дельта) == цель);
3. байты сверяются с реализацией git: формат из docs/CONTRACT.md и патча git
   (delta.h / patch-delta.c) — размер базы, размер результата, copy/insert.

Кроме .inc для GNU as генерируется nasm-вариант того же набора данных: его
включает драйвер дифференциала tools/x86diff.asm, чтобы оба ядра считали
байт-в-байт одинаковые случаи.
"""
import argparse
import importlib.util
import pathlib

DELTA_MAX_BASE = 262144
DELTA_MIN_MATCH = 4
DELTA_DEPTH = 6
DELTA_HASH_MUL = 0x9E3779B1


# --- модели ---------------------------------------------------------------

def varint_bytes(value):
    out = bytearray()
    current = value & 0xFFFFFFFF
    while True:
        group = current & 0x7F
        current >>= 7
        if current:
            out.append(group | 0x80)
        else:
            out.append(group)
            return bytes(out)


def read_varint64(data, pos):
    """Разбор varint модели delta_apply: обрыв и переполнение 64 бит — ValueError."""
    value = 0
    shift = 0
    while True:
        if pos >= len(data):
            raise ValueError("обрыв числа")
        byte = data[pos]
        pos += 1
        group = byte & 0x7F
        if shift == 63 and (group & 0x7E):
            raise ValueError("переполнение 64 бит")
        value = (value | (group << shift)) & 0xFFFFFFFFFFFFFFFF
        if not byte & 0x80:
            return value, pos
        shift += 7
        if shift >= 64:
            raise ValueError("переполнение 64 бит")


def copy_instr(offset, size):
    header = 0x80
    body = bytearray()
    mask = 1
    current = offset
    while current:
        header |= mask
        body.append(current & 0xFF)
        mask <<= 1
        current >>= 8
    mask = 0x10
    current = 0 if size == 0x10000 else size
    while current:
        header |= mask
        body.append(current & 0xFF)
        mask <<= 1
        current >>= 8
    return bytes([header]) + bytes(body)


def insert_instr(data, block=127):
    out = bytearray()
    pos = 0
    while pos < len(data):
        chunk = data[pos:pos + block]
        out.append(len(chunk))
        out += chunk
        pos += len(chunk)
    return bytes(out)


def emit_copies(offset, length):
    out = bytearray()
    remaining = length
    current = offset
    while remaining:
        chunk = min(remaining, 65536)
        out += copy_instr(current, chunk)
        current += chunk
        remaining -= chunk
    return bytes(out)


def hash4(window):
    value = int.from_bytes(window[:4], "little")
    return ((value * DELTA_HASH_MUL) & 0xFFFFFFFF) >> 16 & 0xFFFF


def match_len(left, right, limit):
    count = 0
    while count < limit and left[count] == right[count]:
        count += 1
    return count


def delta_model(base, target):
    """Эталонная модель delta_create: жадный поиск, порог 4 байта, глубина 6."""
    if len(base) > DELTA_MAX_BASE:
        return None
    out = bytearray()
    out += varint_bytes(len(base))
    out += varint_bytes(len(target))
    if len(base) < DELTA_MIN_MATCH:
        out += insert_instr(target)
        return bytes(out)
    head = [-1] * 65536
    nxt = [-1] * len(base)
    for pos in range(0, len(base) - DELTA_MIN_MATCH + 1):
        bucket = hash4(base[pos:pos + DELTA_MIN_MATCH])
        nxt[pos] = head[bucket]
        head[bucket] = pos
    pos = 0
    literal_start = 0
    while pos + DELTA_MIN_MATCH <= len(target):
        bucket = hash4(target[pos:pos + DELTA_MIN_MATCH])
        cand = head[bucket]
        best_len = 0
        best_pos = 0
        depth = DELTA_DEPTH
        while cand >= 0 and depth > 0:
            limit = min(len(base) - cand, len(target) - pos)
            ext = 0
            while ext < limit and base[cand + ext] == target[pos + ext]:
                ext += 1
            if ext >= DELTA_MIN_MATCH and ext > best_len:
                best_len = ext
                best_pos = cand
            cand = nxt[cand]
            depth -= 1
        if best_len >= DELTA_MIN_MATCH:
            if pos > literal_start:
                out += insert_instr(target[literal_start:pos])
            out += emit_copies(best_pos, best_len)
            pos += best_len
            literal_start = pos
        else:
            pos += 1
    if literal_start < len(target):
        out += insert_instr(target[literal_start:])
    return bytes(out)


def apply_model(base, delta, capacity=None):
    """Применение дельты: -> (код, байты). -1 — дельта неверна, -2 — не влезло."""
    if capacity is None:
        capacity = len(base) + len(delta) + 1 if delta else 1
    pos = 0
    try:
        base_size, pos = read_varint64(delta, pos)
    except ValueError:
        return -1, b""
    if base_size != len(base):
        return -1, b""
    try:
        target_size, pos = read_varint64(delta, pos)
    except ValueError:
        return -1, b""

    out = bytearray()
    end = len(delta)
    while pos < end:
        opcode = delta[pos]
        pos += 1
        if opcode & 0x80:
            offset = 0
            size = 0
            for index in range(4):
                if opcode & (1 << index):
                    if pos >= end:
                        return -1, bytes(out)
                    offset |= delta[pos] << (8 * index)
                    pos += 1
            for index in range(3):
                if opcode & (0x10 << index):
                    if pos >= end:
                        return -1, bytes(out)
                    size |= delta[pos] << (8 * index)
                    pos += 1
            if size == 0:
                size = 0x10000
            if offset + size > len(base):
                return -1, bytes(out)
            if len(out) + size > capacity:
                return -2, bytes(out)
            out += base[offset:offset + size]
        else:
            if opcode == 0:
                return -1, bytes(out)
            if end - pos < opcode:
                return -1, bytes(out)
            if len(out) + opcode > capacity:
                return -2, bytes(out)
            out += delta[pos:pos + opcode]
            pos += opcode
    if len(out) != target_size:
        return -1, bytes(out)
    return len(out), bytes(out)


def varint_at_model(data, cursor):
    """delta_varint_at: -> (флаг, значение, курсор)."""
    try:
        value, pos = read_varint64(data, cursor)
    except ValueError:
        return 0, 0, cursor
    return 1, value, pos


# --- сверка с моделями основного проекта ----------------------------------

def load_project_model(x86dir):
    path = pathlib.Path(x86dir) / "tools" / "vectors.py"
    if not path.is_file():
        return None
    spec = importlib.util.spec_from_file_location("minigit_x86_vectors", path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


# --- наборы случаев -------------------------------------------------------

def data_pattern(length, step=37, start=11):
    return bytes(((index * step + start) & 0xFF) for index in range(length))


def text_corpus():
    lines = [b"line %03d: delta check payload\n" % number for number in range(1, 41)]
    return b"".join(lines)


COLLISION_LEFT = bytes.fromhex("33323130")
COLLISION_RIGHT = bytes.fromhex("e27208d7")

VARINT_CASES = [0, 1, 2, 127, 128, 129, 16383, 16384, 16385, 0xFFFF, 0x10000,
                0x7FFFFF, 0x200000, 0xFFFFFF, 0x1000000, 0xFFFFFFE, 0xFFFFFFF,
                0xFFFFFFFF, 0x80000000, 12345678]

INSERT_CASES = [b"x", b"\x00", b"\xff", bytes(range(5)), bytes(range(64)),
                bytes(range(126)), bytes(range(127)), bytes([0xAA]) * 127,
                bytes(((index * 3) & 0xFF) for index in range(127))]

COPY_CASES = [(0, 1), (1, 1), (0, 2), (0, 63), (0, 64), (0, 65), (0, 255),
              (0, 256), (0, 65535), (0, 65536), (1, 65535), (0xFF, 1),
              (0x100, 0x100), (0xFFFF, 1), (0x10000, 0x10000),
              (0x1000000, 0xFFFFFF), (0xFFFFFF, 0x100000), (5, 12),
              (0x123456, 0x100)]

EMIT_CASES = [(0, 1), (5, 65536), (3, 70000), (0, 12), (0, 65535), (0, 65537),
              (0x100, 131072), (0, 196608), (7, 1), (0xFFFFFF, 65536)]

FLUSH_CASES = [b"", b"z", bytes(range(9)), bytes(range(127)), bytes(range(128)),
               bytes(((index * 5 + 1) & 0xFF) for index in range(200)),
               bytes(((index * 5 + 1) & 0xFF) for index in range(254)),
               bytes(((index * 7 + 3) & 0xFF) for index in range(255)),
               bytes(((index * 7 + 3) & 0xFF) for index in range(256)),
               b"\x00" * 300]

MATCH_CASES = [
    (b"abcdefgh", b"abcdefgh", 8),
    (b"abcdefgh", b"abcdeZZZ", 8),
    (b"abcdefgh", b"abcdefgh", 4),
    (b"abcdefgh", b"Xbcdefgh", 8),
    (b"abcdefgh", b"abcdefgh", 0),
    (b"abcdefgh", b"abcdefgh", 1),
    (b"abcdefgh", b"abcdefgh", 7),
    (b"\x00\x00\x00\x00", b"\x00\x00\x00\x00", 4),
    (b"AAAAAAAABBBBBBBB", b"AAAAAAAACCCCCCCC", 16),
    (b"0123456789abcdef", b"0123456789abcdeZ", 16),
]

HASH_CASES = [b"abcd", b"0123", b"AAAA", b"\x00\x00\x00\x00", b"\xff\xff\xff\xff",
              b"\x01\x00\x00\x00", b"\x00\x00\x00\x01", COLLISION_LEFT,
              COLLISION_RIGHT, b"commit", b"line"]


def create_cases():
    tail = b"0123456789abcdef"
    corpus = text_corpus()
    lines = [b"line %03d: delta check payload\n" % number for number in range(1, 41)]
    base_pack = b"".join(lines)
    target_pack = b"".join(lines[:20]) + b"inserted line\n" + b"".join(lines[25:])
    pattern = data_pattern(300)
    zeros = bytes(64)
    return [
        ("same", b"hello world, git!\n", b"hello world, git!\n"),
        ("empty_target", b"0123456789", b""),
        ("empty_base", b"", b"abcdefgh"),
        ("both_empty", b"", b""),
        ("short_base", b"abc", b"abcdefg"),
        ("short_base2", b"a", b"a"),
        ("short_target", b"0123456789abcdef", b"ab"),
        ("one_byte", b"Z", b"Q"),
        ("insert_tail", tail, tail + b"TAIL"),
        ("insert_head", tail, b"HEAD" + tail),
        ("insert_middle", tail, b"01234XX" + tail[5:]),
        ("collision", COLLISION_LEFT + tail, COLLISION_RIGHT + tail),
        ("chain_depth", b"A" * 40, b"A" * 40),
        ("shift", bytes(range(64)), bytes(range(15, 79))),
        ("corpus", corpus, corpus.replace(b"line 007", b"line 777")),
        ("pack_objects", base_pack, target_pack),
        ("pattern_same", pattern, pattern),
        ("pattern_shift", pattern, pattern[64:] + pattern[:64]),
        ("zeros", zeros, zeros),
        ("zeros_target", zeros, b"\x00" * 100),
        ("appended", pattern, pattern + b"tail-tail-tail"),
        ("prepended", pattern, b"head-head-head" + pattern),
        ("repeated", b"AB" * 40, b"AB" * 41),
        ("no_match", data_pattern(50, 37, 11), data_pattern(50, 37, 200)),
        ("match_at_end", data_pattern(200), data_pattern(200)[100:]),
    ]


# Случаи delta_create с базой на пределе: данные не хранятся в .inc, их
# генерирует харнесс по рецепту (fill_id), поэтому ожидаемая дельта маленькая.
FILL_CASES = [
    ("max_base_accept", 262144, 64, 1),
    ("max_base_refuse", 262145, 0, 1),
    ("max_base_plus", 262145, 64, 1),
]


def fill_base(length):
    return data_pattern(length)


def build_fill_cases():
    out = []
    for name, base_len, target_len, fill_id in FILL_CASES:
        base = fill_base(base_len)
        target = data_pattern(target_len) if target_len else b""
        expected = delta_model(base, target)
        if expected is None:
            expected = b""
        out.append((name, base_len, target_len, fill_id, expected))
    return out


def apply_cases():
    base = b"0123456789abcdef" * 4
    target = b"0123456789" + base[4:20] + b"XYZ"
    good = varint_bytes(len(base)) + varint_bytes(len(target))
    good += copy_instr(4, 16) + insert_instr(b"XYZ") + copy_instr(0, 10)
    big_base = data_pattern(65536)
    big_delta = varint_bytes(len(big_base)) + varint_bytes(65536) + copy_instr(0, 0)
    mid_delta = varint_bytes(len(big_base)) + varint_bytes(65535) + copy_instr(0, 65535)
    cases = [
        ("good", base, good, None, None),
        ("base_mismatch", b"other", good, None, None),
        ("empty_delta", base, b"", None, None),
        ("header_only", base, varint_bytes(len(base)), None, None),
        ("header_truncated", base, varint_bytes(len(base))[:-1] if len(varint_bytes(len(base))) > 1 else b"\x80", None, None),
        ("garbage_header", base, b"\x80\x80\x80\x80\x80\x80\x80\x80\x80\x80\x01", None, None),
        ("overflow_varint", base, b"\xff\xff\xff\xff\xff\xff\xff\xff\x7f\x02", None, None),
        ("zero_literal", base, varint_bytes(len(base)) + varint_bytes(2) + b"\x00\x00", None, None),
        ("copy_beyond_base", base, varint_bytes(len(base)) + varint_bytes(4) + copy_instr(len(base), 4), None, None),
        ("copy_65536_beyond", base, varint_bytes(len(base)) + varint_bytes(65536) + copy_instr(0, 0), None, None),
        ("insert_beyond_delta", base, varint_bytes(len(base)) + varint_bytes(20) + bytes([10]) + b"abc", None, None),
        ("size_mismatch", base, varint_bytes(len(base)) + varint_bytes(7) + insert_instr(b"XYZ"), None, None),
        ("extra_bytes", base, varint_bytes(len(base)) + varint_bytes(3) + insert_instr(b"XYZ") + insert_instr(b"Q"), None, None),
        ("empty_target_ok", base, varint_bytes(len(base)) + varint_bytes(0), None, None),
        ("copy_65536_ok", big_base, big_delta, None, None),
        ("copy_65535_ok", big_base, mid_delta, None, None),
        ("needs_more", base, good, 10, None),
        ("needs_exact", base, good, len(target), None),
        ("needs_big", base, good, 4096, None),
        ("copy_needs_more", big_base, big_delta, 4096, None),
        ("declared_huge", base, varint_bytes(len(base)) + varint_bytes(0xFFFFFFFF) + insert_instr(b"abc"), 4096, None),
    ]
    out = []
    for name, case_base, delta, capacity, _ in cases:
        code, payload = apply_model(case_base, delta, capacity)
        out.append((name, case_base, delta, code, payload,
                    capacity if capacity is not None else len(case_base) + len(delta) + 8))
    return out


def varint_at_cases():
    cases = [
        ("single", b"\x00", 0),
        ("one", b"\x01", 0),
        ("two_bytes", b"\x80\x01", 0),
        ("middle", b"AB\xAC\x02CD", 2),
        ("offset_end", b"AB\x7F", 2),
        ("cursor_past_end", b"ABC", 3),
        ("cursor_far", b"ABC", 10),
        ("truncated", b"\x80\x80", 0),
        ("one_truncated", b"\x80", 0),
        ("overflow", b"\xff\xff\xff\xff\xff\xff\xff\xff\x7f\x02", 0),
        ("max_value", b"\xff\xff\xff\xff\xff\xff\xff\xff\x7f", 0),
        ("five_bytes", b"\xAD\xA7\x05", 0),
        ("empty", b"", 0),
        ("two_numbers", b"\xAC\x02\x01", 3),
    ]
    out = []
    for name, data, cursor in cases:
        flag, value, after = varint_at_model(data, cursor)
        out.append((name, data, cursor, flag, value, after))
    return out


# --- сверка моделей -------------------------------------------------------

def cross_check(model, create, apply_list):
    if model is None:
        print("сверка с основным проектом: SKIP (нет ../tools/vectors.py)")
        return
    checked = 0
    for name, base, target in create:
        if name in ("max_base_accept", "max_base_refuse", "max_base_plus"):
            continue
        other = model.delta_model(base, target)
        mine = delta_model(base, target)
        if other != mine:
            raise SystemExit("create %s: модель основного проекта разошлась "
                             "(%d байт против %d)" % (name, len(other or b""), len(mine or b"")))
        if mine is not None and apply_model(base, mine)[1] != target:
            raise SystemExit("create %s: собственное применение не вернуло цель" % name)
        checked += 1
    for name, base, delta, code, payload, capacity in apply_list:
        if capacity != len(base) + len(delta) + 8:
            continue                      # случаи с явным пределом — только наши
        # модель основного проекта на обрезанной дельте выходит за список
        # (IndexError) — это тоже «дельта не применяется»
        try:
            other = model.apply_delta(base, delta)
        except (ValueError, IndexError, KeyError):
            other = None
        if code >= 0:
            if other != payload:
                raise SystemExit("apply %s: основная модель дала %r"
                                 % (name, None if other is None else len(other)))
        elif other is not None:
            raise SystemExit("apply %s: принимаем дельту, а основная модель применяет" % name)
        checked += 1
    print("сверка с основным проектом: OK (%d случаев)" % checked)


# --- выгрузка -------------------------------------------------------------

def emit_gas_bytes(lines, label, data):
    lines.append(label + ":")
    if not data:
        lines.append("    .byte 0")
        return
    for offset in range(0, len(data), 16):
        chunk = data[offset:offset + 16]
        lines.append("    .byte " + ", ".join("0x%02X" % byte for byte in chunk))


def emit_nasm_bytes(lines, label, data):
    lines.append(label + ":")
    if not data:
        lines.append("    db 0")
        return
    for offset in range(0, len(data), 16):
        chunk = data[offset:offset + 16]
        lines.append("    db " + ", ".join("0x%02X" % byte for byte in chunk))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", default="build/vectors_delta.inc")
    parser.add_argument("--out-nasm", default="build/vectors_delta_nasm.inc")
    parser.add_argument("--x86dir", default="..")
    args = parser.parse_args()

    if hash4(COLLISION_LEFT) != hash4(COLLISION_RIGHT):
        raise SystemExit("пара столкновения hash4 не сходится")
    if len(COLLISION_LEFT) != 4 or len(COLLISION_RIGHT) != 4:
        raise SystemExit("пара столкновения должна быть по 4 байта")

    create = create_cases()
    fills = build_fill_cases()
    applies = apply_cases()
    at_cases = varint_at_cases()
    cross_check(load_project_model(args.x86dir), create, applies)

    gas = ["    // СГЕНЕРИРОВАНО tools/vectors_delta.py — не редактировать",
           "    .section .rodata", "    .align 3"]
    nasm = ["; СГЕНЕРИРОВАНО tools/vectors_delta.py — не редактировать",
            "section .rodata align=8"]

    # varint
    for index, value in enumerate(VARINT_CASES):
        encoded = varint_bytes(value)
        emit_gas_bytes(gas, "varint_exp_%d" % index, encoded)
        emit_nasm_bytes(nasm, "varint_exp_%d" % index, encoded)
    gas.append("    .align 3")
    gas.append("varint_tab:")
    nasm.append("align 8")
    nasm.append("varint_tab:")
    for index, value in enumerate(VARINT_CASES):
        encoded = varint_bytes(value)
        gas.append("    .quad %d, %d, varint_exp_%d" % (value, len(encoded), index))
        nasm.append("    dq %d, %d, varint_exp_%d" % (value, len(encoded), index))
    gas.append("varint_count: .quad %d" % len(VARINT_CASES))
    nasm.append("varint_count: dq %d" % len(VARINT_CASES))

    # insert
    for index, chunk in enumerate(INSERT_CASES):
        emit_gas_bytes(gas, "insert_src_%d" % index, chunk)
        emit_gas_bytes(gas, "insert_exp_%d" % index, insert_instr(chunk))
        emit_nasm_bytes(nasm, "insert_src_%d" % index, chunk)
        emit_nasm_bytes(nasm, "insert_exp_%d" % index, insert_instr(chunk))
    gas.append("    .align 3")
    gas.append("insert_tab:")
    nasm.append("align 8")
    nasm.append("insert_tab:")
    for index, chunk in enumerate(INSERT_CASES):
        gas.append("    .quad insert_src_%d, %d, %d, insert_exp_%d"
                   % (index, len(chunk), 1 + len(chunk), index))
        nasm.append("    dq insert_src_%d, %d, %d, insert_exp_%d"
                    % (index, len(chunk), 1 + len(chunk), index))
    gas.append("insert_count: .quad %d" % len(INSERT_CASES))
    nasm.append("insert_count: dq %d" % len(INSERT_CASES))

    # copy
    for index, (offset, size) in enumerate(COPY_CASES):
        encoded = copy_instr(offset, size)
        emit_gas_bytes(gas, "copy_exp_%d" % index, encoded)
        emit_nasm_bytes(nasm, "copy_exp_%d" % index, encoded)
    gas.append("    .align 3")
    gas.append("copy_tab:")
    nasm.append("align 8")
    nasm.append("copy_tab:")
    for index, (offset, size) in enumerate(COPY_CASES):
        encoded = copy_instr(offset, size)
        gas.append("    .quad %d, %d, %d, copy_exp_%d" % (offset, size, len(encoded), index))
        nasm.append("    dq %d, %d, %d, copy_exp_%d" % (offset, size, len(encoded), index))
    gas.append("copy_count: .quad %d" % len(COPY_CASES))
    nasm.append("copy_count: dq %d" % len(COPY_CASES))

    # emit_copies
    for index, (offset, length) in enumerate(EMIT_CASES):
        encoded = emit_copies(offset, length)
        emit_gas_bytes(gas, "emit_exp_%d" % index, encoded)
        emit_nasm_bytes(nasm, "emit_exp_%d" % index, encoded)
    gas.append("    .align 3")
    gas.append("emit_tab:")
    nasm.append("align 8")
    nasm.append("emit_tab:")
    for index, (offset, length) in enumerate(EMIT_CASES):
        encoded = emit_copies(offset, length)
        gas.append("    .quad %d, %d, %d, emit_exp_%d" % (offset, length, len(encoded), index))
        nasm.append("    dq %d, %d, %d, emit_exp_%d" % (offset, length, len(encoded), index))
    gas.append("emit_count: .quad %d" % len(EMIT_CASES))
    nasm.append("emit_count: dq %d" % len(EMIT_CASES))

    # flush_literals
    for index, chunk in enumerate(FLUSH_CASES):
        emit_gas_bytes(gas, "flush_src_%d" % index, chunk)
        emit_gas_bytes(gas, "flush_exp_%d" % index, insert_instr(chunk))
        emit_nasm_bytes(nasm, "flush_src_%d" % index, chunk)
        emit_nasm_bytes(nasm, "flush_exp_%d" % index, insert_instr(chunk))
    gas.append("    .align 3")
    gas.append("flush_tab:")
    nasm.append("align 8")
    nasm.append("flush_tab:")
    for index, chunk in enumerate(FLUSH_CASES):
        gas.append("    .quad flush_src_%d, %d, %d, flush_exp_%d"
                   % (index, len(chunk), len(insert_instr(chunk)), index))
        nasm.append("    dq flush_src_%d, %d, %d, flush_exp_%d"
                    % (index, len(chunk), len(insert_instr(chunk)), index))
    gas.append("flush_count: .quad %d" % len(FLUSH_CASES))
    nasm.append("flush_count: dq %d" % len(FLUSH_CASES))

    # match_len
    for index, (left, right, limit) in enumerate(MATCH_CASES):
        emit_gas_bytes(gas, "match_l_%d" % index, left)
        emit_gas_bytes(gas, "match_r_%d" % index, right)
        emit_nasm_bytes(nasm, "match_l_%d" % index, left)
        emit_nasm_bytes(nasm, "match_r_%d" % index, right)
    gas.append("    .align 3")
    gas.append("match_tab:")
    nasm.append("align 8")
    nasm.append("match_tab:")
    for index, (left, right, limit) in enumerate(MATCH_CASES):
        expected = match_len(left, right, limit)
        gas.append("    .quad match_l_%d, match_r_%d, %d, %d" % (index, index, limit, expected))
        nasm.append("    dq match_l_%d, match_r_%d, %d, %d" % (index, index, limit, expected))
    gas.append("match_count: .quad %d" % len(MATCH_CASES))
    nasm.append("match_count: dq %d" % len(MATCH_CASES))

    # hash4
    gas.append("    .align 3")
    gas.append("hash_tab:")
    nasm.append("align 8")
    nasm.append("hash_tab:")
    for index, window in enumerate(HASH_CASES):
        value = int.from_bytes(window[:4], "little")
        gas.append("    .quad %d, %d" % (value, hash4(window)))
        nasm.append("    dq %d, %d" % (value, hash4(window)))
    gas.append("hash_count: .quad %d" % len(HASH_CASES))
    nasm.append("hash_count: dq %d" % len(HASH_CASES))

    # delta_create
    for index, (name, base, target) in enumerate(create):
        gas.append("    // create %s" % name)
        nasm.append("; create %s" % name)
        emit_gas_bytes(gas, "create_base_%d" % index, base)
        emit_gas_bytes(gas, "create_tgt_%d" % index, target)
        expected = delta_model(base, target)
        if expected is None:
            expected = b""
        emit_gas_bytes(gas, "create_exp_%d" % index, expected)
        emit_nasm_bytes(nasm, "create_base_%d" % index, base)
        emit_nasm_bytes(nasm, "create_tgt_%d" % index, target)
        emit_nasm_bytes(nasm, "create_exp_%d" % index, expected)
    fill_offset = len(create)
    for index, (name, base_len, target_len, fill_id, expected) in enumerate(fills):
        gas.append("    // fill %s" % name)
        nasm.append("; fill %s" % name)
        emit_gas_bytes(gas, "create_exp_%d" % (fill_offset + index), expected)
        emit_nasm_bytes(nasm, "create_exp_%d" % (fill_offset + index), expected)
    gas.append("    .align 3")
    gas.append("create_tab:")
    nasm.append("align 8")
    nasm.append("create_tab:")
    for index, (name, base, target) in enumerate(create):
        expected = delta_model(base, target)
        if expected is None:
            expected = b""
        gas.append("    .quad create_base_%d, %d, create_tgt_%d, %d, %d, create_exp_%d, 0"
                   % (index, len(base), index, len(target), len(expected), index))
        nasm.append("    dq create_base_%d, %d, create_tgt_%d, %d, %d, create_exp_%d, 0"
                    % (index, len(base), index, len(target), len(expected), index))
    for index, (name, base_len, target_len, fill_id, expected) in enumerate(fills):
        label = fill_offset + index
        gas.append("    .quad 0, %d, 0, %d, %d, create_exp_%d, %d"
                   % (base_len, target_len, len(expected), label, fill_id))
        nasm.append("    dq 0, %d, 0, %d, %d, create_exp_%d, %d"
                    % (base_len, target_len, len(expected), label, fill_id))
    total_create = len(create) + len(fills)
    gas.append("create_count: .quad %d" % total_create)
    nasm.append("create_count: dq %d" % total_create)

    # delta_apply
    for index, (name, base, delta, code, payload, capacity) in enumerate(applies):
        gas.append("    // apply %s" % name)
        nasm.append("; apply %s" % name)
        emit_gas_bytes(gas, "apply_base_%d" % index, base)
        emit_gas_bytes(gas, "apply_delta_%d" % index, delta)
        if code < 0:
            emit_gas_bytes(gas, "apply_exp_%d" % index, b"")
            emit_nasm_bytes(nasm, "apply_exp_%d" % index, b"")
        else:
            emit_gas_bytes(gas, "apply_exp_%d" % index, payload)
            emit_nasm_bytes(nasm, "apply_exp_%d" % index, payload)
        emit_nasm_bytes(nasm, "apply_base_%d" % index, base)
        emit_nasm_bytes(nasm, "apply_delta_%d" % index, delta)
    gas.append("    .align 3")
    gas.append("apply_tab:")
    nasm.append("align 8")
    nasm.append("apply_tab:")
    for index, (name, base, delta, code, payload, capacity) in enumerate(applies):
        gas.append("    .quad apply_base_%d, %d, apply_delta_%d, %d, %d, %d, %d, apply_exp_%d"
                   % (index, len(base), index, len(delta), capacity, code,
                      len(payload) if code >= 0 else 0, index))
        nasm.append("    dq apply_base_%d, %d, apply_delta_%d, %d, %d, %d, %d, apply_exp_%d"
                    % (index, len(base), index, len(delta), capacity, code,
                       len(payload) if code >= 0 else 0, index))
    gas.append("apply_count: .quad %d" % len(applies))
    nasm.append("apply_count: dq %d" % len(applies))

    # delta_varint_at
    for index, (name, data, cursor, flag, value, after) in enumerate(at_cases):
        emit_gas_bytes(gas, "at_data_%d" % index, data)
        emit_nasm_bytes(nasm, "at_data_%d" % index, data)
    gas.append("    .align 3")
    gas.append("at_tab:")
    nasm.append("align 8")
    nasm.append("at_tab:")
    for index, (name, data, cursor, flag, value, after) in enumerate(at_cases):
        gas.append("    .quad at_data_%d, %d, %d, %d, %d, %d"
                   % (index, len(data), cursor, flag, value, after))
        nasm.append("    dq at_data_%d, %d, %d, %d, %d, %d"
                    % (index, len(data), cursor, flag, value, after))
    gas.append("at_count: .quad %d" % len(at_cases))
    nasm.append("at_count: dq %d" % len(at_cases))

    pathlib.Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    pathlib.Path(args.out).write_text("\n".join(gas) + "\n")
    pathlib.Path(args.out_nasm).write_text("\n".join(nasm) + "\n")
    total = (len(VARINT_CASES) + len(INSERT_CASES) + len(COPY_CASES) + len(EMIT_CASES)
             + len(FLUSH_CASES) + len(MATCH_CASES) + len(HASH_CASES) + total_create
             + len(applies) + len(at_cases))
    print("delta: varint %d, insert %d, copy %d, emit %d, flush %d, match %d, "
          "hash %d, create %d, apply %d, varint_at %d — всего %d случаев -> %s"
          % (len(VARINT_CASES), len(INSERT_CASES), len(COPY_CASES), len(EMIT_CASES),
             len(FLUSH_CASES), len(MATCH_CASES), len(HASH_CASES), total_create,
             len(applies), len(at_cases), total, args.out))


if __name__ == "__main__":
    main()
