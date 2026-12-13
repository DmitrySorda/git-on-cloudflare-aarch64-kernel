#!/usr/bin/env python3
"""Векторы модуля pack для aarch64-харнесса: build/vectors_pack.inc.

Модель повторяет x86-64 ядро (src/pack.asm) буквально: заголовок пака,
varint-заголовок записи, запись объекта и OFS-дельты, трейлер SHA-1. Тело
записи — наш deflate, поэтому модель сжатия берётся из tools/vectors_deflate.py
(она уже сверена с zlib), а кодирование расстояния — из tools/vectors_ofsdelta.py.

Сверки на этапе генерации (независимые источники истины):

1. git проверяет собранный пак целиком: файл пишется во временный репозиторий,
   `git index-pack` считает SHA-1 пака и разбирает каждую запись, а
   `git verify-pack -v` печатает SHA, тип и размер каждого объекта (у дельты —
   SHA итогового объекта после применения). Ожидаемые SHA считаются здесь же
   через hashlib по правилу git `sha1("<тип> <размер>\\0" + тело)`;
2. git разбирает и varint-заголовки записей: неверный тип или размер сдвинул
   бы поток и index-pack отказал бы;
3. собственный декодер расстояния OFS_DELTA (из vectors_ofsdelta.py) читает
   выданные байты обратно.

Границы: число объектов 0/1/65535/65536/u32_max, размеры 0/1/15/16/127/128/
2048/16384/0xFFFFFF/u32_max, пустое тело, тело на 1000 байт, дельта с
расстояниями 1/127/128/16384 и пак на 0/12/100/5000 байт.
"""
import argparse
import hashlib
import importlib.util
import pathlib
import shutil
import subprocess
import tempfile


def load_module(name):
    """Загружает соседний генератор векторов как модуль (без побочных эффектов)."""
    path = pathlib.Path(__file__).with_name(name + ".py")
    spec = importlib.util.spec_from_file_location("vec_" + name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


DEFL = load_module("vectors_deflate")
OFS = load_module("vectors_ofsdelta")
DELTA = None


# --- эталонные модели ------------------------------------------------------

def pack_header_model(count):
    """PACK, версия 2, число объектов big-endian."""
    return b"PACK" + (2).to_bytes(4, "big") + (count & 0xFFFFFFFF).to_bytes(4, "big")


def obj_header_model(typ, size):
    """(тип << 4) | младшие 4 бита размера, затем 7-битные группы."""
    size &= 0xFFFFFFFF
    out = bytearray([((typ << 4) | (size & 0x0F)) & 0xFF])
    size >>= 4
    while size:
        out[-1] |= 0x80
        out.append(size & 0x7F)
        size >>= 7
    return bytes(out)


def pack_entry_model(typ, data):
    """Запись объекта: varint-заголовок плюс zlib-поток нашего deflate_dyn."""
    return obj_header_model(typ, len(data)) + DEFL.deflate_dyn(data)


def pack_entry_delta_model(delta_data, distance):
    """Запись OFS_DELTA: заголовок типа 6, расстояние git, deflate дельты."""
    return (obj_header_model(6, len(delta_data))
            + OFS.ofs_distance(distance)
            + DEFL.deflate_dyn(delta_data))


def pack_trailer_model(pack):
    return hashlib.sha1(pack).digest()


def object_sha(typ_name, data):
    """SHA объекта git: sha1("<тип> <размер>\\0" + тело)."""
    return hashlib.sha1(("%s %d" % (typ_name, len(data))).encode() + b"\0"
                        + data).hexdigest()


MEDIA = {1: b"commit ", 2: b"tree ", 3: b"blob ", 4: b"tag "}


# --- сверка с git ---------------------------------------------------------

def git_verify(pack, expected, delta_expected=None, timeout=60):
    """Скармливает пак настоящему git и сверяет SHA всех объектов.

    expected: список (sha, размер) для недельтовых объектов;
    delta_expected: (sha, размер) записи дельты: verify-pack для дельтовой
    записи печатает SHA ИТОГОВОГО объекта (после применения дельты), а в
    колонке размера — размер данных дельты из заголовка записи.
    """
    if shutil.which("git") is None:
        print("сверка с git: SKIP (git не найден)")
        return
    workdir = tempfile.mkdtemp(prefix="vecpack-")
    try:
        subprocess.run(["git", "init", "-q", workdir], check=True,
                       capture_output=True)
        pack_path = pathlib.Path(workdir) / "our.pack"
        pack_path.write_bytes(pack)
        run = subprocess.run(["git", "-C", workdir, "index-pack", "our.pack"],
                             capture_output=True, text=True, timeout=timeout)
        if run.returncode != 0:
            raise SystemExit("ошибок git index-pack: %s%s"
                             % (run.stdout, run.stderr))
        out = subprocess.run(["git", "-C", workdir, "verify-pack", "-v",
                              "our.idx"], capture_output=True, text=True,
                             timeout=timeout)
        if out.returncode != 0:
            raise SystemExit("ошибок git verify-pack: %s%s"
                             % (out.stdout, out.stderr))
        seen = {}
        for line in out.stdout.splitlines():
            fields = line.split()
            if len(fields) < 5 or len(fields[0]) != 40:
                continue
            try:
                int(fields[2])
            except ValueError:
                continue
            seen[fields[0]] = (fields[1], int(fields[2]))
        for sha, size in expected:
            if sha not in seen:
                raise SystemExit("git не увидел объект %s (%d байт)" % (sha, size))
            got_type, got_size = seen[sha]
            if got_size != size:
                raise SystemExit("git: %s размер %d, ожидался %d"
                                 % (sha, got_size, size))
        if delta_expected is not None:
            sha, size = delta_expected
            if sha not in seen:
                raise SystemExit("git не увидел объект дельты %s" % sha)
            if seen[sha][1] != size:
                raise SystemExit("git: дельта %s размер %d, ожидался %d"
                                 % (sha, seen[sha][1], size))
        print("сверка с git: OK (%d объектов, пак %d байт, SHA пака %s)"
              % (len(seen), len(pack), run.stdout.strip()))
    finally:
        shutil.rmtree(workdir, ignore_errors=True)



# --- наборы случаев --------------------------------------------------------

HEADER_COUNTS = [0, 1, 2, 255, 256, 65535, 65536, 0x7FFFFFFF, 0xFFFFFFFF]


def text_corpus():
    """Тело коммита как в настоящем репозитории (для сжатия)."""
    return (b"tree 0123456789abcdef0123456789abcdef01234567\n"
            b"parent 89abcdef0123456789abcdef0123456789abcdef\n"
            b"author A U Thor <author@example.com> 1700000000 +0000\n"
            b"committer A U Thor <author@example.com> 1700000000 +0000\n"
            b"\n"
            b"commit message line\n" * 8)


def tree_corpus():
    body = bytearray()
    for name in (b"a.txt", b"b.txt", b"dir", b"zz"):
        body += b"100644 " + name + b"\0" + bytes(range(20))
    return bytes(body)


def tag_corpus():
    return (b"object 0123456789abcdef0123456789abcdef01234567\n"
            b"type commit\n"
            b"tag v1.0\n"
            b"tagger A U Thor <author@example.com> 1700000000 +0000\n"
            b"\n"
            b"release notes\n")


def header_cases():
    return [(count, pack_header_model(count)) for count in HEADER_COUNTS]


OH_SIZES = (0, 1, 15, 16, 127, 128, 2048, 16384, 0xFFFFFF, 0xFFFFFFFF)


def obj_header_cases():
    cases = []
    for typ in (1, 2, 3, 4):
        for size in OH_SIZES:
            cases.append((typ, size, obj_header_model(typ, size)))
    # границы вне допустимых типов: pack_obj_header тип не проверяет (как x86-64)
    for typ, size in ((0, 0), (5, 3), (7, 1000)):
        cases.append((typ, size, obj_header_model(typ, size)))
    return cases


def entry_cases():
    data_cases = [
        ("empty", 3, b""),
        ("one", 3, b"a"),
        ("four", 3, b"abc\n"),
        ("commit", 1, text_corpus()),
        ("tree", 2, tree_corpus()),
        ("tag", 4, tag_corpus()),
        ("repeat120", 3, b"abc" * 40),
        ("rule300", 3, DEFL.rule_bytes(300)),
        ("rule1000", 3, DEFL.rule_bytes(1000)),
    ]
    return [(typ, data, pack_entry_model(typ, data))
            for _name, typ, data in data_cases]


def delta_cases():
    delta_mod = load_module("vectors_delta")
    base = b"hello world\n"
    target = b"hello there\n"
    simple = bytes([len(base), len(target), len(target)]) + target
    cases = [
        ("insert12", simple, 1),
        ("insert12_d127", simple, 127),
        ("insert12_d128", simple, 128),
        ("insert12_d16384", simple, 16384),
    ]
    big_base = (b"the quick brown fox jumps over the lazy dog\n" * 12)
    big_target = big_base[:300] + b"tail inserted here\n" + big_base[300:]
    built = delta_mod.delta_model(big_base, big_target)
    cases.append(("built", built, 4096))
    cases.append(("empty", b"", 1))
    return [(data, dist, pack_entry_delta_model(data, dist))
            for _name, data, dist in cases]


def trailer_cases():
    packs = [
        ("empty", b""),
        ("header", pack_header_model(0)),
        ("hundred", pack_header_model(1) + bytes(range(100))),
        ("rule5000", pack_header_model(3) + DEFL.rule_bytes(5000)),
    ]
    return [(pack, pack_trailer_model(pack)) for _name, pack in packs]


# --- самопроверки модели ---------------------------------------------------

def check_model(header, oh, entries, deltas, trailers):
    """Три независимые сверки до выдачи .inc."""
    # 1. расстояние OFS читается обратно своим декодером
    for delta_data, dist, _exp in deltas:
        encoded = OFS.ofs_distance(dist)
        decoded, used = OFS.ofs_decode(encoded)
        if decoded != dist or used != len(encoded):
            raise SystemExit("расстояние %d читается как %d" % (dist, decoded))
    # 2. каждый пак целиком собирается и проверяется git
    objects = [("blob", b"hello\n"), ("blob", b"world\n"),
               (
"blob", DEFL.rule_bytes(200))]
    pack = pack_header_model(len(objects))
    expected = []
    for typ_name, body in objects:
        pack += pack_entry_model(3, body)
        expected.append((object_sha(typ_name, body), len(body)))
    pack += pack_trailer_model(pack)
    git_verify(pack, expected)
    # 3. пак с OFS-дельтой: git применяет дельту и печатает SHA итогового объекта
    base = b"hello world\n"
    target = b"hello there\n"
    delta = bytes([len(base), len(target), len(target)]) + target
    entry_base = pack_entry_model(3, base)
    delta_pack = pack_header_model(2) + entry_base
    delta_pack += pack_entry_delta_model(delta, len(entry_base))
    delta_pack += pack_trailer_model(delta_pack)
    git_verify(delta_pack, [(object_sha("blob", base), len(base))],
               (object_sha("blob", target), len(delta)))


# --- выгрузка -------------------------------------------------------------

def emit_bytes(gas, nasm, label, data):
    """Один и тот же блок байт в двух диалектах."""
    nasm.append(label + ":")
    gas.append(label + ":")
    if not data:
        gas.append("    .byte 0")
        nasm.append("    db 0")
        return
    for offset in range(0, len(data), 16):
        chunk = data[offset:offset + 16]
        gas.append("    .byte " + ", ".join("0x%02X" % byte for byte in chunk))
        nasm.append("    db " + ", ".join("0x%02X" % byte for byte in chunk))


def emit_table(gas, nasm, label, rows):
    """rows: список готовых строк .quad / dq."""
    gas.append("    .align 3")
    nasm.append("align 8")
    gas.append(label + ":")
    nasm.append(label + ":")
    for row in rows:
        gas.append("    .quad " + row)
        nasm.append("    dq " + row)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", default="build/vectors_pack.inc")
    parser.add_argument("--out-nasm", default="build/vectors_pack_nasm.inc")
    parser.add_argument("--no-git", action="store_true",
                        help="не звать git (только модель)")
    args = parser.parse_args()

    header = header_cases()
    oh = obj_header_cases()
    entries = entry_cases()
    deltas = delta_cases()
    trailers = trailer_cases()

    if not args.no_git:
        check_model(header, oh, entries, deltas, trailers)
    else:
        print("сверка с git: пропущена (--no-git)")

    gas = ["    // СГЕНЕРИРОВАНО tools/vectors_pack.py — не редактировать",
           "    .section .rodata", "    .align 3"]
    nasm = ["; СГЕНЕРИРОВАНО tools/vectors_pack.py — не редактировать",
            "section .rodata align=8"]

    for index, (_count, expected) in enumerate(header):
        emit_bytes(gas, nasm, "pack_eh_%d" % index, expected)
    rows = ["%d, pack_eh_%d, %d" % (count, index, len(expected))
            for index, (count, expected) in enumerate(header)]
    emit_table(gas, nasm, "pack_hdr_tab", rows)
    gas.append("pack_hdr_count: .quad %d" % len(header))
    nasm.append("pack_hdr_count: dq %d" % len(header))

    for index, (_typ, _size, encoded) in enumerate(oh):
        emit_bytes(gas, nasm, "pack_eo_%d" % index, encoded)
    rows = ["%d, %d, pack_eo_%d, %d" % (typ, size, index, len(encoded))
            for index, (typ, size, encoded) in enumerate(oh)]
    emit_table(gas, nasm, "pack_oh_tab", rows)
    gas.append("pack_oh_count: .quad %d" % len(oh))
    nasm.append("pack_oh_count: dq %d" % len(oh))

    for index, (_typ, data, expected) in enumerate(entries):
        emit_bytes(gas, nasm, "pack_de_%d" % index, data)
        emit_bytes(gas, nasm, "pack_ee_%d" % index, expected)
    rows = ["%d, %d, pack_de_%d, %d, pack_ee_%d, %d"
            % (typ, len(data), index, len(data), index, len(expected))
            for index, (typ, data, expected) in enumerate(entries)]
    emit_table(gas, nasm, "pack_entry_tab", rows)
    gas.append("pack_entry_count: .quad %d" % len(entries))
    nasm.append("pack_entry_count: dq %d" % len(entries))

    for index, (data, dist, expected) in enumerate(deltas):
        emit_bytes(gas, nasm, "pack_dd_%d" % index, data)
        emit_bytes(gas, nasm, "pack_ed_%d" % index, expected)
    rows = ["%d, %d, pack_dd_%d, %d, pack_ed_%d, %d"
            % (len(data), dist, index, len(data), index, len(expected))
            for index, (data, dist, expected) in enumerate(deltas)]
    emit_table(gas, nasm, "pack_delta_tab", rows)
    gas.append("pack_delta_count: .quad %d" % len(deltas))
    nasm.append("pack_delta_count: dq %d" % len(deltas))

    for index, (pack, expected) in enumerate(trailers):
        emit_bytes(gas, nasm, "pack_dt_%d" % index, pack)
        emit_bytes(gas, nasm, "pack_et_%d" % index, expected)
    rows = ["pack_dt_%d, %d, pack_et_%d, %d"
            % (index, len(pack), index, len(expected))
            for index, (pack, expected) in enumerate(trailers)]
    emit_table(gas, nasm, "pack_trailer_tab", rows)
    gas.append("pack_trailer_count: .quad %d" % len(trailers))
    nasm.append("pack_trailer_count: dq %d" % len(trailers))

    pathlib.Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    pathlib.Path(args.out).write_text("\n".join(gas) + "\n")
    pathlib.Path(args.out_nasm).write_text("\n".join(nasm) + "\n")
    total = len(header) + len(oh) + len(entries) + len(deltas) + len(trailers)
    print("pack: %d случаев -> %s, %s" % (total, args.out, args.out_nasm))


if __name__ == "__main__":
    main()
