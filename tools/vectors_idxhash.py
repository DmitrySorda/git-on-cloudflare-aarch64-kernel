#!/usr/bin/env python3
"""Векторы хеш-таблицы objects.idx для aarch64-харнесса.

Модель повторяет x86-64 ядро (src/idxhash.asm) буквально: гнездо из первых
16 hex-символов SHA, линейное пробирование, сверка всех 40 байт, повторный SHA
не вставляется, поиск идёт к строке по сохранённому смещению, а проверка
«это начало строки» даёт -1 для таблицы от другого индекса.

Сверки на этапе генерации:

1. SHA настоящие: берутся из hashlib по номеру объекта, поэтому индекс
   выглядит как настоящий objects.idx мини-гита;
2. каждая вставка и каждый поиск независимо пересчитываются перебором строк
   (медленный путь без таблицы): найденное смещение обязано указывать на
   строку с тем же SHA, а «не найдено» — на отсутствие такой строки;
3. числа и типы в строках разбираются тем же правилом, что
   odb_idx_parse_line (независимая вторая копия разбора в этом файле).

Границы: пустой индекс, один, 16 и 40 строк, число бит 0/1/3/4/5/6/8, дубли
SHA, кластер коллизий (8 строк с одинаковыми первыми 16 hex), нехватка
таблицы (-2), битая строка (-1), таблица от другого индекса (-1 в поиске),
тело нулевой длины, нехватка вместимости (-3), отказ callback (-2) и короткое
чтение (-2), верхний регистр hex в индексе.
"""
import argparse
import hashlib
import pathlib


HEXSET = set(b"0123456789abcdefABCDEF")


def slot_model(text40):
    """idxhash_slot: первые 8 байт SHA как big-endian (регистр не важен)."""
    value = 0
    for index in range(16):
        char = text40[index]
        digit = (char | 0x20) - 0x30
        if digit >= 10:
            digit -= 39
        value = ((value << 4) | digit) & 0xFFFFFFFFFFFFFFFF
    return value


def parse_at(data, offset):
    """odb_idx_parse_line от смещения offset: (тип, смещение, размер) или None."""
    limit = len(data)
    if offset + 40 > limit:
        return None
    if any(byte not in HEXSET for byte in data[offset:offset + 40]):
        return None
    index = offset + 40
    fields = []
    for _name in ("type", "offset", "size"):
        if index >= limit or data[index] != ord(" "):
            return None
        index += 1
        value = 0
        digits = 0
        while index < limit and 0x30 <= data[index] <= 0x39:
            if value > (2 ** 64 - 1) // 10:
                return None
            if value == (2 ** 64 - 1) // 10 and data[index] > 0x35:
                return None
            value = value * 10 + (data[index] - 0x30)
            index += 1
            digits += 1
        if digits == 0:
            return None
        fields.append(value)
    if index < limit and data[index] != 10:
        return None
    typ, off, size = fields
    if typ < 1 or typ > 4:
        return None
    return typ, off, size


def line_offsets(data):
    out = []
    offset = 0
    limit = len(data)
    while offset < limit:
        out.append(offset)
        newline = data.find(b"\n", offset)
        if newline < 0:
            break
        offset = newline + 1
    return out


def build_model(idx, nbits):
    """odb_idx_hash_build: (код, таблица)."""
    mask = (1 << nbits) - 1
    table = [-1] * (mask + 1)
    inserted = 0
    for offset in line_offsets(idx):
        if parse_at(idx, offset) is None:
            return -1, None
        slot = slot_model(idx[offset:offset + 40]) & mask
        probes = 0
        while True:
            entry = table[slot]
            if entry == -1:
                table[slot] = offset
                inserted += 1
                break
            if entry < len(idx) and idx[entry:entry + 40] == idx[offset:offset + 40]:
                break
            probes += 1
            slot = (slot + 1) & mask
            if probes > mask:
                return -2, None
    return inserted, table


def find_model(idx, table, nbits, query):
    """odb_idx_hash_find: (код, тип, смещение, размер)."""
    mask = (1 << nbits) - 1
    slot = slot_model(query) & mask
    probes = 0
    while True:
        entry = table[(slot + probes) & mask]
        if entry == -1:
            return 0, 0, 0, 0
        if entry >= len(idx):
            return -1, 0, 0, 0
        if entry != 0 and idx[entry - 1] != 10:
            return -1, 0, 0, 0
        parsed = parse_at(idx, entry)
        if parsed is None:
            return -1, 0, 0, 0
        if idx[entry:entry + 40] == query:
            return 1, parsed[0], parsed[1], parsed[2]
        probes += 1
        if probes > mask:
            return 0, 0, 0, 0


def get_model(idx, table, nbits, query, capacity, callback):
    """odb_get_hashed: (код, смещение в теле, длина)."""
    code, _typ, offset, size = find_model(idx, table, nbits, query)
    if code == -1:
        return -1, 0, 0
    if code == 0:
        return -4, 0, 0
    if capacity < size:
        return -3, 0, 0
    if callback:
        return -2, offset, size
    return size, offset, size


def sha_hex(label):
    return hashlib.sha1(label.encode()).hexdigest().encode()


def line(text, typ, offset, size, newline=True):
    tail = b"\n" if newline else b""
    return (text + b" %d %d %d" % (typ, offset, size)) + tail


def body_bytes(size, start=0):
    return bytes(((start + index) * 37 + 11) & 0xFF for index in range(size))


def build_fixtures():
    fixtures = []
    fixtures.append({"name": "empty", "idx": b"", "nbits": 4,
                     "find_all": [], "get_all": []})
    one = sha_hex("one")
    fixtures.append({"name": "one", "idx": line(one, 3, 12, 345),
                     "nbits": 4, "find_all": [one, sha_hex("two")],
                     "get_all": [(one, 400), (one, 344), (one, 0)]})
    zero = sha_hex("zero")
    fixtures.append({"name": "empty_body", "idx": line(zero, 1, 0, 0),
                     "nbits": 4, "find_all": [zero],
                     "get_all": [(zero, 16)]})
    many = [sha_hex("many%d" % index) for index in range(16)]
    many_idx = b"".join(line(many[index], index % 4 + 1, index * 7,
                         index * 13 + 1) for index in range(16))
    fixtures.append({"name": "sixteen", "idx": many_idx, "nbits": 5,
                     "find_all": [many[0], many[7], many[15], sha_hex("absent")],
                     "get_all": [(many[1], 400)]})
    dup = sha_hex("dup")
    fixtures.append({"name": "dupes",
                     "idx": line(dup, 3, 10, 20) + line(dup, 1, 99, 77),
                     "nbits": 4, "find_all": [dup],
                     "get_all": [(dup, 100)]})
    prefix = b"0123456789abcdef"
    cluster = [prefix + (b"%024x" % index) for index in range(8)]
    cluster_idx = b"".join(line(cluster[index], 3, index * 5, index + 1)
                            for index in range(8))
    fixtures.append({"name": "collide8", "idx": cluster_idx, "nbits": 3,
                     "find_all": cluster + [prefix + b"f" * 24],
                     "get_all": [(cluster[3], 100)]})
    fixtures.append({"name": "collide_n0", "idx": cluster_idx, "nbits": 0,
                     "find_all": [], "get_all": []})
    small = [sha_hex("small%d" % index) for index in range(3)]
    small_idx = b"".join(line(small[index], 3, index, index + 1)
                          for index in range(3))
    fixtures.append({"name": "small_table", "idx": small_idx, "nbits": 1,
                     "find_all": [], "get_all": []})
    fixtures.append({"name": "bad_line",
                     "idx": line(one, 3, 1, 2) + b"garbage line\n",
                     "nbits": 4, "find_all": [], "get_all": []})
    forty = [sha_hex("forty%d" % index) for index in range(40)]
    forty_idx = b"".join(line(forty[index], index % 4 + 1, index * 3,
                          index * 2 + 1) for index in range(40))
    fixtures.append({"name": "forty", "idx": forty_idx, "nbits": 6,
                     "find_all": [forty[0], forty[20], forty[39], sha_hex("nope40")],
                     "get_all": [(forty[20], 400), (forty[20], 41)]})
    upper = sha_hex("upper").upper()
    fixtures.append({"name": "upper_hex", "idx": line(upper, 3, 5, 6),
                     "nbits": 4, "find_all": [sha_hex("upper"), upper],
                     "get_all": []})
    four = [sha_hex("four%d" % index) for index in range(4)]
    four_idx = b"".join(line(four[index], 3, index, index + 1)
                         for index in range(4))
    fixtures.append({"name": "bits8", "idx": four_idx, "nbits": 8,
                     "find_all": four, "get_all": []})
    fixtures.append({"name": "wrong_table", "idx": four_idx,
                     "find_idx": b"", "nbits": 8,
                     "find_all": [four[0]], "get_all": []})
    return fixtures


def fixture_expectations(fixtures):
    """Считает ожидания модели и независимо сверяет их перебором строк."""
    for fixture in fixtures:
        build_idx = fixture["idx"]
        find_idx = fixture.get("find_idx", build_idx)
        nbits = fixture["nbits"]
        code, table = build_model(build_idx, nbits)
        fixture["build_code"] = code
        fixture["body"] = body_bytes(400)
        finds = []
        for query in fixture.get("find_all", []):
            if table is None:
                break
            result = find_model(find_idx, table, nbits, query)
            finds.append((query, result))
            straight = [parse_at(find_idx, offset)
                        for offset in line_offsets(find_idx)
                        if find_idx[offset:offset + 40] == query]
            if result[0] == 1:
                if not straight or straight[0] != (result[1], result[2], result[3]):
                    raise SystemExit("поиск %r в %s: таблица %r, перебор %r"
                                     % (query, fixture["name"], result, straight))
            elif result[0] == 0 and straight:
                raise SystemExit("поиск %r в %s: «нет», а перебор нашёл"
                                 % (query, fixture["name"]))
        fixture["finds"] = finds
        gets = []
        queries = fixture.get("get_all", [])
        for qi, (query, capacity) in enumerate(queries):
            if table is None:
                break
            for callback in (0, 1, 2):
                result = get_model(find_idx, table, nbits, query, capacity,
                                   callback)
                gets.append((qi, capacity, callback, result))
        fixture["gets"] = gets
        fixture["get_queries"] = queries if table is not None else []


def slot_cases():
    cases = []
    labels = [b"0" * 16, b"f" * 16, b"0123456789abcdef", b"FEDCBA9876543210",
              b"0123456789ABCDEF", b"fedcba9876543210", sha_hex("slot")]
    for label in labels:
        cases.append((label, slot_model(label)))
    return cases


def line_end_cases():
    bodies = [(b"abc\n"), (b"abc"), (b""), (b"\nabc\n"), (b"abc\ndef\n")]
    cases = []
    for content in bodies:
        found = content.find(b"\n")
        expect = found + 1 if found >= 0 else len(content)
        cases.append((content, 0, expect))
    return cases


def emit_bytes(gas, nasm, label, data):
    gas.append(label + ":")
    nasm.append(label + ":")
    if not data:
        gas.append("    .byte 0")
        nasm.append("    db 0")
        return
    for offset in range(0, len(data), 16):
        chunk = data[offset:offset + 16]
        gas.append("    .byte " + ", ".join("0x%02X" % byte for byte in chunk))
        nasm.append("    db " + ", ".join("0x%02X" % byte for byte in chunk))


def emit_quads(gas, nasm, label, rows):
    gas.append("    .align 3")
    nasm.append("align 8")
    gas.append(label + ":")
    nasm.append(label + ":")
    for row in rows:
        gas.append("    .quad " + row)
        nasm.append("    dq " + row)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", default="build/vectors_idxhash.inc")
    parser.add_argument("--out-nasm", default="build/vectors_idxhash_nasm.inc")
    args = parser.parse_args()

    fixtures = build_fixtures()
    fixture_expectations(fixtures)
    slots = slot_cases()
    lines = line_end_cases()

    gas = ["    // СГЕНЕРИРОВАНО tools/vectors_idxhash.py — не редактировать",
           "    .section .rodata", "    .align 3"]
    nasm = ["; СГЕНЕРИРОВАНО tools/vectors_idxhash.py — не редактировать",
            "section .rodata align=8"]

    for index, (text, _value) in enumerate(slots):
        emit_bytes(gas, nasm, "ix_sd_%d" % index, text)
    emit_quads(gas, nasm, "ix_slot_tab",
               ["ix_sd_%d, %d, 0" % (index, value)
                for index, (_text, value) in enumerate(slots)])
    gas.append("ix_slot_count: .quad %d" % len(slots))
    nasm.append("ix_slot_count: dq %d" % len(slots))

    for index, (content, _start, _expect) in enumerate(lines):
        emit_bytes(gas, nasm, "ix_ld_%d" % index, content)
    emit_quads(gas, nasm, "ix_line_tab",
               ["ix_ld_%d, %d, %d, %d" % (index, len(content), start, expect)
                for index, (content, start, expect) in enumerate(lines)])
    gas.append("ix_line_count: .quad %d" % len(lines))
    nasm.append("ix_line_count: dq %d" % len(lines))

    for fi, fixture in enumerate(fixtures):
        emit_bytes(gas, nasm, "ix_idx_%d" % fi, fixture["idx"])
        emit_bytes(gas, nasm, "ix_find_%d" % fi,
                   fixture.get("find_idx", fixture["idx"]))
        emit_bytes(gas, nasm, "ix_body_%d" % fi, fixture["body"])
        rows = []
        for qi, (query, result) in enumerate(fixture["finds"]):
            emit_bytes(gas, nasm, "ix_q_%d_%d" % (fi, qi), query)
            rows.append("ix_q_%d_%d, %d, %d, %d, %d, 0"
                        % (fi, qi, result[0], result[1], result[2], result[3]))
        emit_quads(gas, nasm, "ix_fq_%d" % fi, rows)
        for qi, (query, _capacity) in enumerate(fixture["get_queries"]):
            emit_bytes(gas, nasm, "ix_g_%d_%d" % (fi, qi), query)
        rows = []
        for qi, capacity, callback, result in fixture["gets"]:
            rows.append("ix_g_%d_%d, %d, %d, %d, %d, %d"
                        % (fi, qi, result[0], capacity, callback,
                           result[2], result[1]))
        emit_quads(gas, nasm, "ix_gq_%d" % fi, rows)
        gas.append(".set ix_fcount_%d, %d" % (fi, len(fixture["finds"])))
        nasm.append("ix_fcount_%d equ %d" % (fi, len(fixture["finds"])))
        gas.append(".set ix_gcount_%d, %d" % (fi, len(fixture["gets"])))
        nasm.append("ix_gcount_%d equ %d" % (fi, len(fixture["gets"])))

    rows = []
    for fi, fixture in enumerate(fixtures):
        rows.append("ix_idx_%d, %d, ix_find_%d, %d, %d, %d, ix_fq_%d, "
                    "ix_fcount_%d, ix_gq_%d, ix_gcount_%d, ix_body_%d"
                    % (fi, len(fixture["idx"]), fi,
                       len(fixture.get("find_idx", fixture["idx"])),
                       fixture["nbits"], fixture["build_code"], fi, fi,
                       fi, fi, fi))
    emit_quads(gas, nasm, "ix_fix_tab", rows)
    gas.append("ix_fix_count: .quad %d" % len(fixtures))
    nasm.append("ix_fix_count: dq %d" % len(fixtures))

    pathlib.Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    pathlib.Path(args.out).write_text("\n".join(gas) + "\n")
    pathlib.Path(args.out_nasm).write_text("\n".join(nasm) + "\n")
    total = len(slots) + len(lines) + len(fixtures)
    for fixture in fixtures:
        total += len(fixture["finds"]) + len(fixture["gets"])
    print("idxhash: %d случаев -> %s, %s" % (total, args.out, args.out_nasm))


if __name__ == "__main__":
    main()
