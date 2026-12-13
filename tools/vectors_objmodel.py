#!/usr/bin/env python3
"""Векторы объектной модели для aarch64-харнесса: build/vectors_objmodel.inc.

Модель повторяет x86-64 ядро (src/objmodel.asm) буквально: разбор и сборка
заголовка объекта, hex <-> двоичный SHA, поля коммита. Независимые сверки на
этапе генерации:

1. сборка заголовка сверяется с настоящим git: для объектов временного
   репозитория (blob, tree, commit, annotated tag — включая пустой файл)
   проверяется, что sha1(наш заголовок + тело) равен SHA, который даёт
   git rev-parse;
2. разбор полей коммита сверяется с git: первый tree и родители из
   commit_next_sha совпадают с `git rev-parse <sha>^{tree}` и
   `git rev-list --parents -n1`;
3. разбор заголовка на тех же объектах даёт тип git и смещение тела ровно
   по длине собранного заголовка.

Границы: все 4 типа, размеры 0/1/55/56/120, 65535, 2^32-1 и 2^64-1; битые
заголовки (нет NUL, ведущий ноль, знак, не цифра, обрезанный размер, не
ключевое слово); hex в обоих регистрах и с ошибкой в разных позициях;
коммиты с одним и двумя родителями, с ложными строками tree/parent в
сообщении, без tree, с обрезанным hex и с пустым телом.
"""
import argparse
import hashlib
import importlib.util
import pathlib
import shutil
import subprocess
import tempfile


def load_module(name):
    path = pathlib.Path(__file__).with_name(name + ".py")
    spec = importlib.util.spec_from_file_location("vec_" + name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


# --- эталонные модели ------------------------------------------------------

HEX = b"0123456789abcdefABCDEF"
NAMES = {1: b"commit ", 2: b"tree ", 3: b"blob ", 4: b"tag "}


def parse_header_model(data):
    """obj_parse_header: (тип, смещение тела) или (0, 0)."""
    n = len(data)
    if n < 6:
        return 0, 0
    first = data[0]
    if first == ord("c"):
        if n < 7 or data[1:7] != b"ommit ":
            return 0, 0
        typ, index = 1, 7
    elif first == ord("t"):
        if data[1:2] == b"r":
            if data[2:5] != b"ee ":
                return 0, 0
            typ, index = 2, 5
        elif data[1:2] == b"a":
            if data[2:4] != b"g ":
                return 0, 0
            typ, index = 4, 4
        else:
            return 0, 0
    elif first == ord("b"):
        if data[1:5] != b"lob ":
            return 0, 0
        typ, index = 3, 5
    else:
        return 0, 0
    if index >= n:
        return 0, 0
    char = data[index]
    if char < 0x30 or char > 0x39:
        return 0, 0
    if char == 0x30:
        index += 1
        if index >= n or data[index] != 0:
            return 0, 0
        return typ, index + 1
    index += 1
    while True:
        if index >= n:
            return 0, 0
        char = data[index]
        if 0x30 <= char <= 0x39:
            index += 1
            continue
        if char != 0:
            return 0, 0
        return typ, index + 1


def encode_header_model(typ, size):
    """obj_header_encode: "<тип> <десятичный размер>\\0"."""
    if typ not in NAMES:
        return b""
    return NAMES[typ] + str(size).encode() + b"\0"


def hex_to_bin_model(text):
    if len(text) != 40:
        return None
    out = bytearray()
    for index in range(0, 40, 2):
        pair = text[index:index + 2]
        if any(char not in HEX for char in pair):
            return None
        out.append(int(pair, 16))
    return bytes(out)


def is_hex_line(piece):
    return len(piece) == 40 and all(char in HEX for char in piece)


def next_sha_model(body, cursor):
    """commit_next_sha: (hex40, тип 1/2, курсор) или None."""
    n = len(body)
    start = cursor
    while start < n:
        eol = body.find(b"\n", start)
        if eol < 0:
            eol = n
        length = eol - start
        if length == 0:
            return None
        line = body[start:eol]
        nxt = eol if eol >= n else eol + 1
        if length == 45 and line[:5] == b"tree " and is_hex_line(line[5:]):
            return line[5:], 1, nxt
        if length == 47 and line[:7] == b"parent " and is_hex_line(line[7:]):
            return line[7:], 2, nxt
        start = eol + 1
    return None


def all_shas_model(body):
    out = []
    cursor = 0
    while True:
        got = next_sha_model(body, cursor)
        if got is None:
            return out
        text, kind, cursor = got
        out.append((text, kind))


def tree_sha_model(body):
    for text, kind in all_shas_model(body):
        if kind == 1:
            binary = hex_to_bin_model(text)
            if binary is None:
                return None
            return binary
    return None


# --- сверка с git ---------------------------------------------------------

def git_run(args, workdir=None, check=True, timeout=60):
    run = subprocess.run(["git"] + args, capture_output=True, timeout=timeout,
                         cwd=workdir)
    if check and run.returncode != 0:
        raise SystemExit("git %s: %s" % (" ".join(args), run.stderr.decode()))
    return run


def git_objects():
    """Настоящие объекты всех четырёх типов из временного репозитория."""
    workdir = tempfile.mkdtemp(prefix="vecobj-")
    try:
        for args in (["init", "-q", "-b", "master"],
                     ["config", "user.email", "a@example.com"],
                     ["config", "user.name", "A U Thor"],
                     ["config", "commit.gpgsign", "false"]):
            git_run(args, workdir, check=True)
        (pathlib.Path(workdir) / "a.txt").write_text("hello\n")
        (pathlib.Path(workdir) / "empty.bin").write_bytes(b"")
        git_run(["add", "-A"], workdir, check=True)
        git_run(["commit", "-q", "-m", "first\n\ntree ffffffffffffffffffffffffffffffffffffffff"],
                workdir, check=True)
        (pathlib.Path(workdir) / "b.txt").write_text("world\n" * 20)
        git_run(["add", "-A"], workdir, check=True)
        git_run(["commit", "-q", "-m", "second"], workdir, check=True)
        git_run(["tag", "-a", "v1", "-m", "tag message"], workdir, check=True)
        git_run(["checkout", "-q", "-b", "side"], workdir, check=True)
        (pathlib.Path(workdir) / "c.txt").write_text("side\n")
        git_run(["add", "-A"], workdir, check=True)
        git_run(["commit", "-q", "-m", "side commit"], workdir, check=True)
        git_run(["checkout", "-q", "master"], workdir, check=True)
        git_run(["merge", "-q", "--no-ff", "-m", "merge", "side"],
                workdir, check=True)
        names = {
            "commit": "HEAD",
            "commit_root": "HEAD~2",
            "tree": "HEAD^{tree}",
            "tag": "v1",
            "blob": "HEAD:a.txt",
            "blob_empty": "HEAD:empty.bin",
        }
        objects = []
        for label, spec in names.items():
            sha = git_run(["rev-parse", spec], workdir, check=True).stdout.decode().strip()
            typ = git_run(["cat-file", "-t", sha], workdir,
                          check=True).stdout.decode().strip()
            # cat-file <тип> отдаёт СЫРОЕ тело: -p для дерева печатает
            # человекочитаемый список и для сверки SHA не годится
            body = git_run(["cat-file", typ, sha], workdir, check=True).stdout
            parents = git_run(["rev-list", "--parents", "-n1", sha], workdir,
                              check=True).stdout.decode().split()
            tree = b""
            if typ == "commit":
                tree = git_run(["rev-parse", sha + "^{tree}"], workdir,
                               check=True).stdout.strip()
            objects.append((label, typ, sha, body, parents[1:] if parents else [],
                            tree))
        return objects
    finally:
        shutil.rmtree(workdir, ignore_errors=True)


def git_cross_check(cases_parse, cases_encode, cases_cns, cases_cts):
    """Сверяет модели с git на настоящих объектах."""
    if shutil.which("git") is None:
        print("сверка с git: SKIP (git не найден)")
        return
    types = {b"commit": 1, b"tree": 2, b"blob": 3, b"tag": 4}
    objects = git_objects()
    for label, typ, sha, body, parents, tree in objects:
        typ_num = types[typ.encode()]
        header = encode_header_model(typ_num, len(body))
        if hashlib.sha1(header + body).hexdigest() != sha:
            raise SystemExit("заголовок %s: git даёт %s, наш %s"
                             % (label, sha,
                                hashlib.sha1(header + body).hexdigest()))
        parsed_type, offset = parse_header_model(header + body)
        if parsed_type != typ_num or offset != len(header):
            raise SystemExit("разбор %s: тип %d, смещение %d (ожидались %d и %d)"
                             % (label, parsed_type, offset, typ_num,
                                len(header)))
        if typ == "commit":
            # оракул — сам git: дерево из rev-parse и родители из rev-list
            model = all_shas_model(body)
            model_tree = [text for text, kind in model if kind == 1]
            if not model_tree or model_tree[0] != tree:
                raise SystemExit("коммит %s: git даёт tree %s, модель %s"
                                 % (sha, tree.decode(),
                                    model_tree[0] if model_tree else None))
            model_parents = [text for text, kind in model if kind == 2]
            if [p.encode() for p in parents] != model_parents:
                raise SystemExit("коммит %s: родители %s, модель %s"
                                 % (sha, parents, model_parents))
    print("сверка с git: OK (%d объектов, включая слияние с двумя родителями)"
          % len(objects))
    return objects


# --- наборы случаев --------------------------------------------------------

def header_bytes(count):
    return bytes((index * 37 + 11) & 0xFF for index in range(count))


def parse_cases():
    cases = [
        ("tree_min", b"tree 0\0"),
        ("tree_1", b"tree 1\0x"),
        ("tree_55", b"tree 55\0" + header_bytes(55)),
        ("tree_56", b"tree 56\0" + header_bytes(56)),
        ("blob_0", b"blob 0\0"),
        ("blob_120", b"blob 120\0" + header_bytes(120)),
        ("commit_7", b"commit 7\0" + header_bytes(7)),
        ("commit_120", b"commit 120\0" + header_bytes(120)),
        ("tag_56", b"tag 56\0" + header_bytes(56)),
        ("tag_5", b"tag 5\0" + header_bytes(5)),
        ("blob_u64max", b"blob 18446744073709551615\0"),
        ("blob_one", b"blob 1\0a"),
        ("bad_empty", b""),
        ("bad_short", b"blob"),
        ("bad_no_nul", b"tag 0"),
        ("bad_no_size", b"blob \0"),
        ("bad_leading_zero", b"blob 007\0"),
        ("bad_zero_extra", b"blob 07\0"),
        ("bad_plus", b"blob +5\0"),
        ("bad_minus", b"blob -5\0"),
        ("bad_nondigit", b"blob 5x\0"),
        ("bad_space", b"blob  5\0"),
        ("bad_commit_kw", b"commix 5\0"),
        ("bad_blob_kw", b"blobb 5\0"),
        ("bad_tree_kw", b"trees 5\0"),
        ("bad_tag_kw", b"tagx 5\0"),
        ("bad_tree_kw2", b"treez 5\0"),
        ("bad_type", b"bogus 5\0"),
        ("bad_first", b"x"),
        ("bad_commit_no_space", b"commit5\0"),
    ]
    out = []
    for name, data in cases:
        typ, offset = parse_header_model(data)
        out.append((name, data, typ, offset))
    return out


def encode_cases():
    cases = []
    for typ in (1, 2, 3, 4):
        for size in (0, 1, 55, 56, 120, 65535, 0xFFFFFFFF):
            encoded = encode_header_model(typ, size)
            cases.append((typ, size, encoded))
    for typ in (0, 5, 6, 7):
        cases.append((typ, 10, b""))
    return cases


def hex_to_bin_cases():
    lower = b"0123456789abcdef0123456789abcdef01234567"
    upper = lower.upper()
    mixed = b"aBcDeF0123456789abcdef0123456789ABCDEF01"
    bad_first = b"g" + lower[1:]
    bad_last = lower[:39] + b"z"
    bad_mid = lower[:20] + b"-" + lower[21:]
    bad_upper = lower[:10] + b"G" + lower[11:]
    cases = [("lower", lower), ("upper", upper), ("mixed", mixed),
             ("bad_first", bad_first), ("bad_last", bad_last),
             ("bad_mid", bad_mid), ("bad_upper", bad_upper)]
    out = []
    for name, text in cases:
        binary = hex_to_bin_model(text)
        out.append((name, text, binary))
    return out


def bin_to_hex_cases():
    digests = [("counting", bytes(range(20))),
               ("zeros", bytes(20)),
               ("ones", bytes([0xFF] * 20)),
               ("abc", hashlib.sha1(b"abc").digest())]
    return [(name, data, data.hex().encode()) for name, data in digests]


TREE = b"tree 0123456789abcdef0123456789abcdef01234567"
TREE2 = b"tree fedcba9876543210fedcba9876543210fedcba98"
PARENT = b"parent 89abcdef0123456789abcdef0123456789abcdef"
PARENT2 = b"parent 0123456789abcdef0123456789abcdef01234567"


def commit_bodies():
    return [
        ("root", (TREE + b"\n"
                  b"author A U Thor <a@example.com> 1700000000 +0000\n"
                  b"committer A U Thor <a@example.com> 1700000000 +0000\n"
                  b"\n"
                  b"first commit\n")),
        ("one_parent", (TREE + b"\n" + PARENT + b"\n"
                        b"author A U Thor <a@example.com> 1700000001 +0000\n"
                        b"\n"
                        b"second commit\n")),
        ("merge", (TREE2 + b"\n" + PARENT + b"\n" + PARENT2 + b"\n"
                   b"author A U Thor <a@example.com> 1700000002 +0000\n"
                   b"\n"
                   b"merge\n")),
        ("message_fake", (TREE + b"\n"
                          b"author A U Thor <a@example.com> 1700000003 +0000\n"
                          b"\n"
                          b"tree 0000000000000000000000000000000000000000\n"
                          b"parent 1111111111111111111111111111111111111111\n")),
        ("no_tree", (b"author A U Thor <a@example.com> 1700000004 +0000\n"
                     b"\n"
                     b"no tree line\n")),
        ("short_hex", (b"tree 0123456789abcdef0123456789abcdef0123456\n"
                       + TREE + b"\n"
                       b"\n"
                       b"short tree line skipped\n")),
        ("bad_hex", (b"tree 0123456789abcdef0123456789abcdef0123456z\n"
                     + TREE2 + b"\n"
                     b"\n"
                     b"bad tree line skipped\n")),
        ("junk_before", (b"junk line\n" + TREE + b"\n"
                         b"\n"
                         b"junk before tree\n")),
        ("upper_hex", (b"tree 0123456789ABCDEF0123456789ABCDEF01234567\n"
                       b"\n"
                       b"upper case hex\n")),
        ("no_newline_at_end", TREE2),
        ("empty", b""),
        ("only_message", b"\nmessage only\n"),
        ("parent_first", (PARENT2 + b"\n" + TREE + b"\n"
                          b"\n"
                          b"parent before tree\n")),
    ]


# --- выгрузка -------------------------------------------------------------

def emit_bytes(gas, nasm, label, data):
    gas.append(label + ":")
    nasm.append(label + ":")
    if not data:
        gas.append("    .byte 0")
        nasm.append("    db 0")
        return
    for offset in range(0, len(data), 16):
        chunk = data[offset:offset + 16]
        gas.append("    .byte " + ", ".join("0x%02X" % b for b in chunk))
        nasm.append("    db " + ", ".join("0x%02X" % b for b in chunk))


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
    parser.add_argument("--out", default="build/vectors_objmodel.inc")
    parser.add_argument("--out-nasm", default="build/vectors_objmodel_nasm.inc")
    parser.add_argument("--no-git", action="store_true")
    args = parser.parse_args()

    parse_list = parse_cases()
    encode_list = encode_cases()
    h2b_list = hex_to_bin_cases()
    b2h_list = bin_to_hex_cases()
    bodies = commit_bodies()
    cns_list = [(name, body, all_shas_model(body)) for name, body in bodies]
    cts_list = [(name, body, tree_sha_model(body)) for name, body in bodies]

    if not args.no_git:
        git_cross_check(parse_list, encode_list, cns_list, cts_list)
    else:
        print("сверка с git: пропущена (--no-git)")

    gas = ["    // СГЕНЕРИРОВАНО tools/vectors_objmodel.py — не редактировать",
           "    .section .rodata", "    .align 3"]
    nasm = ["; СГЕНЕРИРОВАНО tools/vectors_objmodel.py — не редактировать",
            "section .rodata align=8"]

    for index, (_name, data, _typ, _off) in enumerate(parse_list):
        emit_bytes(gas, nasm, "om_pd_%d" % index, data)
    emit_quads(gas, nasm, "om_parse_tab",
               ["om_pd_%d, %d, %d, %d" % (index, len(data), typ, offset)
                for index, (_n, data, typ, offset) in enumerate(parse_list)])
    gas.append("om_parse_count: .quad %d" % len(parse_list))
    nasm.append("om_parse_count: dq %d" % len(parse_list))

    for index, (_typ, _size, encoded) in enumerate(encode_list):
        emit_bytes(gas, nasm, "om_ee_%d" % index, encoded)
    emit_quads(gas, nasm, "om_encode_tab",
               ["%d, %d, om_ee_%d, %d" % (typ, size, index, len(encoded))
                for index, (typ, size, encoded) in enumerate(encode_list)])
    gas.append("om_encode_count: .quad %d" % len(encode_list))
    nasm.append("om_encode_count: dq %d" % len(encode_list))

    for index, (_name, text, binary) in enumerate(h2b_list):
        emit_bytes(gas, nasm, "om_hd_%d" % index, text)
        emit_bytes(gas, nasm, "om_he_%d" % index, binary or b"")
    emit_quads(gas, nasm, "om_h2b_tab",
               ["om_hd_%d, om_he_%d, %d" % (index, index, 1 if binary else 0)
                for index, (_n, _t, binary) in enumerate(h2b_list)])
    gas.append("om_h2b_count: .quad %d" % len(h2b_list))
    nasm.append("om_h2b_count: dq %d" % len(h2b_list))

    for index, (_name, data, text) in enumerate(b2h_list):
        emit_bytes(gas, nasm, "om_bd_%d" % index, data)
        emit_bytes(gas, nasm, "om_be_%d" % index, text)
    emit_quads(gas, nasm, "om_b2h_tab",
               ["om_bd_%d, om_be_%d" % (index, index)
                for index in range(len(b2h_list))])
    gas.append("om_b2h_count: .quad %d" % len(b2h_list))
    nasm.append("om_b2h_count: dq %d" % len(b2h_list))

    for index, (_name, body, matches) in enumerate(cns_list):
        emit_bytes(gas, nasm, "om_cd_%d" % index, body)
        kinds = [kind for _text, kind in matches]
        sha_blob = b"".join(text for text, _kind in matches)
        emit_bytes(gas, nasm, "om_ck_%d" % index,
                   b"".join(kind.to_bytes(8, "little") for kind in kinds))
        emit_bytes(gas, nasm, "om_cs_%d" % index, sha_blob)
    emit_quads(gas, nasm, "om_cns_tab",
               ["om_cd_%d, %d, %d, om_ck_%d, om_cs_%d"
                % (index, len(body), len(matches), index, index)
                for index, (_n, body, matches) in enumerate(cns_list)])
    gas.append("om_cns_count: .quad %d" % len(cns_list))
    nasm.append("om_cns_count: dq %d" % len(cns_list))

    for index, (_name, _body, tree) in enumerate(cts_list):
        emit_bytes(gas, nasm, "om_ct_%d" % index, tree or b"")
    emit_quads(gas, nasm, "om_cts_tab",
               ["om_cd_%d, %d, %d, om_ct_%d"
                % (index, len(body), 1 if tree else 0, index)
                for index, (_n, body, tree) in enumerate(cts_list)])
    gas.append("om_cts_count: .quad %d" % len(cts_list))
    nasm.append("om_cts_count: dq %d" % len(cts_list))

    pathlib.Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    pathlib.Path(args.out).write_text("\n".join(gas) + "\n")
    pathlib.Path(args.out_nasm).write_text("\n".join(nasm) + "\n")
    total = (len(parse_list) + len(encode_list) + len(h2b_list)
             + len(b2h_list) + len(cns_list) + len(cts_list))
    print("objmodel: %d случаев -> %s, %s" % (total, args.out, args.out_nasm))


if __name__ == "__main__":
    main()
