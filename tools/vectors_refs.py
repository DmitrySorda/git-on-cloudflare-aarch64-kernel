#!/usr/bin/env python3
"""Векторы слоя ссылок для aarch64-харнесса: build/vectors_refs.inc.

Модель повторяет x86-64 ядро (src/refs.asm) буквально — правила имён
check_refname_format, разбор свободного файла ссылки, последний компонент
имени, перечисление и двоичный поиск в packed-refs, разбор строк objects.idx.

Независимые сверки на этапе генерации:

1. ref_name_valid сверяется с настоящим git: `git check-ref-format <имя>`
   (без флагов) на каждом случае; расхождение останавливает генерацию;
2. packed-refs настоящий: во временном репозитории создаются ветки и теги
   (включая annotated — у него в файле есть строка '^'), затем
   `git pack-refs --all`, и перечисление ядра сверяется с
   `git for-each-ref --format='%(objectname) %(refname)'`;
3. двоичный поиск проверяется на том же файле: каждое имя из git находится,
   выдуманное — нет.

Границы: все правила имён (включая ../, //, .lock, @{, ~^:?*, \\, пробелы,
пустые компоненты, '.', 0x7F и байты 128..255), packed-refs с шапкой, с
peeled-строками, неотсортированный, без последнего перевода строки, с
мусорными строками и с hex в верхнем регистре; строки индекса с типами 1..4,
нулевыми и максимальными числами и со всеми видами порчи.
"""
import argparse
import pathlib
import shutil
import subprocess
import tempfile


# --- таблицы разрядов (как ref_disp/ref_hex/ref_space в x86-64 ядре) ------

def disp_table():
    """ref_disp: таблица разрядов git (refname_disposition) как в x86-64 ядре."""
    rows = [
        [4] * 16,                                   # 0x00-0x0F
        [4] * 16,                                   # 0x10-0x1F
        [4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 5, 0, 0, 0, 2, 1],   # 0x20-0x2F
        [0] * 10 + [4, 0, 0, 0, 0, 4],              # 0x30-0x3F
        [0] * 16,                                   # 0x40-0x4F
        [0] * 11 + [4, 4, 0, 4, 0],                 # 0x50-0x5F
        [0] * 16,                                   # 0x60-0x6F
        [0] * 11 + [3, 0, 0, 4, 4],                 # 0x70-0x7F
    ]
    table = bytearray(256)
    for row_index, row in enumerate(rows):
        for column_index, value in enumerate(row):
            table[row_index * 16 + column_index] = value
    return bytes(table)


HEX_DISPOSITION = set()
for _code in range(0x30, 0x3A):
    HEX_DISPOSITION.add(_code)
for _code in range(0x41, 0x47):
    HEX_DISPOSITION.add(_code)
for _code in range(0x61, 0x67):
    HEX_DISPOSITION.add(_code)


def is_hex_char(code):
    return code in HEX_DISPOSITION


def is_space_byte(code):
    return code in (0x09, 0x0A, 0x0D, 0x20)


DISP = disp_table()


# --- модели ----------------------------------------------------------------

def name_valid_model(name):
    """ref_name_valid: правила check_refname_format без флагов."""
    n = len(name)
    if n == 0:
        return 0
    if n == 1 and name[0] == ord("@"):
        return 0
    component = 0
    seen_slash = 0
    for index, byte in enumerate(name):
        kind = DISP[byte]
        if kind == 1:                      # '/'
            if component == 0:
                return 0
            if component >= 5 and name[index - 5] == ord(".") \
                    and name[index - 4:index] == b"lock":
                return 0
            component = 0
            seen_slash = 1
            continue
        if kind == 2:                      # '.'
            if component == 0:
                return 0
            if name[index - 1] == ord("."):
                return 0
        elif kind == 3:                    # '{'
            if component != 0 and name[index - 1] == ord("@"):
                return 0
        elif kind != 0:
            return 0
        component += 1
    if component == 0:
        return 0
    if component >= 5 and name[n - 5] == ord(".") and name[n - 4:] == b"lock":
        return 0
    if name[-1] == ord("."):
        return 0
    return 1 if seen_slash else 0


def parse_loose_model(data):
    """ref_parse_loose: (код, значение) — значение None / 20 байт / (начало, длина)."""
    end = len(data)
    while end and is_space_byte(data[end - 1]):
        end -= 1
    if end == 0:
        return 0, None
    if end >= 4 and data[:4] == b"ref:":
        index = 4
        while index < end and is_space_byte(data[index]):
            index += 1
        return 2, (index, end - index)
    if end != 40:
        return 0, None
    if any(not is_hex_char(byte) for byte in data[:40]):
        return 0, None
    return 1, bytes.fromhex(data[:40].decode())


def short_name_model(name):
    """ref_short_name: (смещение последнего компонента, длина) или None."""
    if not name_valid_model(name):
        return None
    position = 0
    last = 0
    for index, byte in enumerate(name):
        if byte == ord("/"):
            last = index
    del position
    return last + 1, len(name) - last - 1


def packed_records_model(content):
    """refs_next_packed: список (hex_off, name_off, name_len)."""
    out = []
    end = len(content)
    cursor = 0
    while cursor < end:
        eol = content.find(b"\n", cursor)
        if eol < 0:
            eol = end
        nxt = eol + 1 if eol < end else eol
        if eol != cursor and content[cursor] not in (ord("#"), ord("^")) \
                and eol - cursor >= 42 \
                and all(is_hex_char(byte) for byte in content[cursor:cursor + 40]) \
                and content[cursor + 40] == ord(" "):
            out.append((cursor, cursor + 41, eol - (cursor + 41)))
        cursor = nxt
    return out


def ref_line(content, start, end):
    if end - start < 42:
        return False
    if content[start] in (ord("#"), ord("^")):
        return False
    for index in range(40):
        if not is_hex_char(content[start + index]):
            return False
    return content[start + 40] == ord(" ")


def find_packed_model(content, name):
    """refs_find_packed: (код, (hex_off, name_off, name_len)) — как x86-64 ядро."""
    if not content or not name:
        return -1, None
    lo, hi = 0, len(content)
    while lo < hi:
        mid = lo + (hi - lo) // 2
        start = mid
        while start > lo and content[start - 1] != 10:
            start -= 1
        end = start
        while end < hi and content[end] != 10:
            end += 1
        if not ref_line(content, start, end):
            if content[start:start + 1] == b"^" and start > lo:
                prev_end = start - 1
                prev_start = prev_end
                while prev_start > lo and content[prev_start - 1] != 10:
                    prev_start -= 1
                if ref_line(content, prev_start, prev_end):
                    start, end = prev_start, prev_end
                else:
                    lo = end + 1
                    continue
            else:
                lo = end + 1
                continue
        record = content[start + 41:end]
        order = 0
        while True:
            if order >= len(name):
                order = 0 if order == len(record) else -1
                break
            if order >= len(record):
                order = -1
                break
            if record[order] < name[order]:
                order = -1
                break
            if record[order] > name[order]:
                order = 1
                break
            order += 1
        if order < 0:
            lo = end + 1
            continue
        if order > 0:
            hi = start
            continue
        return 1, (start, start + 41, len(record))
    return 0, None


def idx_parse_model(line, end):
    """odb_idx_parse_line: (тип, смещение, размер) или None."""
    if len(line) + 0 < 0:
        return None
    data = line
    limit = end
    if limit > len(data):
        limit = len(data)
    if 40 > limit:
        return None
    if any(not is_hex_char(byte) for byte in data[:40]):
        return None
    index = 40
    fields = []
    for name in ("type", "offset", "size"):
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
        if name != "size" and index >= limit:
            return None
    if index < limit and data[index] != 10:
        return None
    typ, offset, size = fields
    if typ < 1 or typ > 4:
        return None
    return typ, offset, size


# --- сверки с git ---------------------------------------------------------

def git_check_names(cases):
    """git check-ref-format как оракул ref_name_valid."""
    if shutil.which("git") is None:
        print("сверка имён с git: SKIP")
        return
    for name, expected in cases:
        run = subprocess.run([b"git", b"check-ref-format", name],
                             capture_output=True)
        if (run.returncode == 0) != bool(expected):
            raise SystemExit("имя %r: ядро говорит %d, git — %d"
                             % (name, expected, 0 if run.returncode else 1))
    print("сверка имён с git check-ref-format: OK (%d случаев)" % len(cases))


def git_run(args, workdir, check=True, timeout=60):
    run = subprocess.run(["git"] + args, capture_output=True, timeout=timeout,
                         cwd=workdir)
    if check and run.returncode != 0:
        raise SystemExit("git %s: %s" % (" ".join(args), run.stderr.decode()))
    return run


def git_packed_refs():
    """Настоящий packed-refs: перечисление и двоичный поиск сверяются с git."""
    if shutil.which("git") is None:
        print("сверка packed-refs с git: SKIP")
        return b"", []
    workdir = tempfile.mkdtemp(prefix="vecrefs-")
    try:
        for args in (["init", "-q", "-b", "master"],
                     ["config", "user.email", "a@example.com"],
                     ["config", "user.name", "A U Thor"],
                     ["config", "commit.gpgsign", "false"]):
            git_run(args, workdir)
        (pathlib.Path(workdir) / "a.txt").write_text("hello\n")
        git_run(["add", "-A"], workdir)
        git_run(["commit", "-q", "-m", "first"], workdir)
        (pathlib.Path(workdir) / "b.txt").write_text("world\n")
        git_run(["add", "-A"], workdir)
        git_run(["commit", "-q", "-m", "second"], workdir)
        for ref in ("refs/heads/feature/x", "refs/heads/release/1.0",
                    "refs/heads/zzz-last"):
            git_run(["branch", ref], workdir)
        git_run(["tag", "light"], workdir)
        git_run(["tag", "-a", "annotated", "-m", "annotated tag"], workdir)
        git_run(["update-ref", "refs/keep/only-packed", "HEAD"], workdir)
        git_run(["pack-refs", "--all"], workdir)
        content = (pathlib.Path(workdir) / ".git" / "packed-refs").read_bytes()
        listing = git_run(["for-each-ref",
                           "--format=%(objectname) %(refname)"],
                          workdir).stdout.decode().splitlines()
        expected = []
        for line in listing:
            parts = line.split(" ")
            if len(parts) == 2:
                expected.append((parts[0].encode(), parts[1].encode()))
        model = packed_records_model(content)
        got = [(content[hx:hx + 40], content[nm:nm + ln]) for hx, nm, ln in model]
        if got != expected:
            raise SystemExit("packed-refs: git перечисляет %r, модель %r"
                             % (expected, got))
        for _hex, name in expected:
            code, found = find_packed_model(content, name)
            if code != 1 or found is None:
                raise SystemExit("двоичный поиск не нашёл %r" % name)
            if content[found[1]:found[1] + found[2]] != name:
                raise SystemExit("двоичный поиск вернул другое имя на %r" % name)
        for miss in (b"refs/heads/nope", b"refs/heads/master0",
                     b"refs/heads/master/x", b"refs/heads/ma",
                     b"refs/heads/master-long-tail", b"a"):
            code, found = find_packed_model(content, miss)
            if code != 0:
                raise SystemExit("двоичный поиск нашёл несуществующее %r" % miss)
        print("сверка packed-refs с git: OK (%d ссылок, файл %d байт)"
              % (len(expected), len(content)))
        return content, expected
    finally:
        shutil.rmtree(workdir, ignore_errors=True)


# --- наборы случаев --------------------------------------------------------

def name_cases():
    names = [
        b"refs/heads/main",
        b"refs/heads/master",
        b"refs/tags/v1.0",
        b"refs/heads/feature/x",
        b"refs/heads/a.b",
        b"refs/heads/a{b",
        b"refs/heads/x@y",
        b"refs/heads/x.locked",
        b"refs/heads/xLock",
        b"refs/heads/a\xffb",
        b"refs/\x80",
        b"x/y",
        b"refs/heads/a/b/c",
        b"HEAD",
        b"",
        b"@",
        b"refs",
        b"refs/heads/.hidden",
        b"refs/heads/.",
        b"refs/heads/..",
        b"refs/heads/...",
        b"refs//x",
        b"/refs/x",
        b"refs/x/",
        b"refs/x.",
        b"refs/x.lock",
        b"refs/x.lock/y",
        b"refs/x..y",
        b"refs/a..b",
        b"refs/heads/x.lock",
        b"refs/@{x",
        b"refs/x@{",
        b"refs/a*b",
        b"refs/a b",
        b"refs/a~b",
        b"refs/a^b",
        b"refs/a:b",
        b"refs/a?b",
        b"refs/a[b",
        b"refs/a\\b",
        b"refs/a\x01b",
        b"refs/a\x7eb",
        b"refs/a\x7fb",
        b"refs/a\tb",
        b"refs/a\nb",
        b"refs/a{b",
        b"refs/a}b",
        b"refs/x@y",
        b"refs/heads/{x",
        b"refs/heads/}",
    ]
    seen = set()
    out = []
    for name in names:
        if name in seen:
            continue
        seen.add(name)
        out.append((name, name_valid_model(name)))
    return out


def loose_cases():
    sha = b"0123456789abcdef0123456789abcdef01234567"
    cases = [
        ("sha_newline", sha + b"\n"),
        ("sha_plain", sha),
        ("sha_spaces", sha + b"  \n\t \r"),
        ("sha_upper", sha.upper() + b"\n"),
        ("symref", b"ref: refs/heads/main\n"),
        ("symref_plain", b"ref: refs/heads/main"),
        ("symref_nospace", b"ref:refs/heads/main\n"),
        ("symref_empty", b"ref:"),
        ("symref_space", b"ref:  "),
        ("symref_blank_after", b"ref:   refs/x  \n"),
        ("bad_too_long", sha + b"0\n"),
        ("bad_short", sha[:39] + b"\n"),
        ("bad_hex", sha[:10] + b"g" + sha[11:] + b"\n"),
        ("bad_empty", b""),
        ("bad_spaces", b"   \n\t"),
        ("bad_prefix", b"reff: refs/heads/main\n"),
        ("bad_bin", b"\x00" * 40),
        ("ref_only_4", b"ref:"),
    ]
    out = []
    for name, data in cases:
        code, value = parse_loose_model(data)
        if code == 1:
            payload = value
            plen = 20
        elif code == 2:
            offset, length = value
            payload = data[offset:offset + length]
            plen = length
        else:
            payload = b""
            plen = 0
        out.append((name, data, code, payload, plen))
    return out


def short_name_cases():
    names = [b"refs/heads/main", b"refs/tags/v1.0", b"refs/heads/feature/x",
             b"refs/heads/a.b", b"HEAD", b"refs/heads/.hidden",
             b"refs/x.lock", b"refs/heads/x/", b"", b"x/y"]
    out = []
    for name in names:
        model = short_name_model(name)
        out.append((name, model))
    return out


def packed_cases(git_content):
    sha = b"0123456789abcdef0123456789abcdef01234567"
    sha2 = b"fedcba9876543210fedcba9876543210fedcba98"
    sha3 = b"AABBCCDDEEFF00112233445566778899AABBCCDD"
    cases = [
        ("empty", b""),
        ("header_only", b"# pack-refs with: peeled fully-peeled sorted \n"),
        ("typical", (b"# pack-refs with: peeled fully-peeled sorted \n"
                     + sha + b" refs/heads/main\n"
                     + sha2 + b" refs/tags/v1\n"
                     + b"^" + sha3 + b"\n")),
        ("no_header", sha + b" refs/heads/main\n" + sha2 + b" refs/heads/zzz\n"),
        ("no_last_newline", sha + b" refs/heads/main\n" + sha2 + b" refs/heads/zzz"),
        ("garbage_lines", (b"# header\n"
                           + b"\n"
                           + b"garbage without sha\n"
                           + sha + b"  refs/heads/double-space\n"
                           + sha[:39] + b" refs/heads/short\n"
                           + sha2 + b" refs/heads/ok\n"
                           + b"^" + sha3)),
        ("peel_before_name", (b"^" + sha3 + b"\n"
                              + sha + b" refs/heads/main\n")),
        ("unsorted", (sha2 + b" refs/heads/zzz\n"
                      + sha + b" refs/heads/aaa\n")),
        ("upper_hex", sha3 + b" refs/heads/upper\n"),
        ("single", sha + b" refs/heads/only"),
        ("crlf", sha + b" refs/heads/crlf\r\n"),
        ("bad_hex", b"zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz refs/heads/x\n"),
    ]
    out = []
    if git_content:
        cases.append(("git_repo", git_content))
    for name, content in cases:
        out.append((name, content, packed_records_model(content)))
    return out


def find_cases(packed_list, git_names):
    out = []
    index = {}
    for name, content, _recs in packed_list:
        index[name] = content
    def add(label, content, query, code, found):
        out.append((label, content, query, code, found))
    typical = index["typical"]
    sha3 = b"AABBCCDDEEFF00112233445566778899AABBCCDD"
    for label, query, expected in (
            ("first", b"refs/heads/main", 1),
            ("tag", b"refs/tags/v1", 1),
            ("missing_mid", b"refs/heads/other", 0),
            ("prefix_short", b"refs/heads/mai", 0),
            ("longer", b"refs/heads/main2", 0),
            ("header_line", b"# pack-refs with:", 0),
            ("peel_line", b"^" + sha3, 0)):
        code, found = find_packed_model(typical, query)
        if code != expected:
            raise SystemExit("поиск %r: модель дала %d, ожидалось %d"
                             % (query, code, expected))
        add("typ_" + label, typical, query, code, found)
    for label, query in (("empty_query", b""), ("single_hit", b"refs/heads/only"),
                         ("single_miss", b"refs/heads/nope")):
        content = index["single"]
        code, found = find_packed_model(content, query)
        add(label, content, query, code, found)
    for label, query in (("unsorted_hit", b"refs/heads/aaa"),
                         ("unsorted_zzz", b"refs/heads/zzz"),
                         ("unsorted_mid", b"refs/heads/mmm")):
        content = index["unsorted"]
        code, found = find_packed_model(content, query)
        add(label, content, query, code, found)
    add("empty_content", b"", b"refs/heads/main",
        find_packed_model(b"", b"refs/heads/main")[0], None)
    add("garbage", index["garbage_lines"], b"refs/heads/ok",
        find_packed_model(index["garbage_lines"], b"refs/heads/ok")[0],
        find_packed_model(index["garbage_lines"], b"refs/heads/ok")[1])
    if git_names:
        content = git_content = index.get("git_repo")
        for _hex, name in git_names:
            code, found = find_packed_model(git_content, name)
            add("git_" + name.decode().replace("/", "_"), git_content, name,
                code, found)
    return out


def idx_cases():
    sha = b"0123456789abcdef0123456789abcdef01234567"
    cases = [
        ("blob", sha + b" 3 12 345\n"),
        ("commit_off0", sha + b" 1 0 0\n"),
        ("tag_max", sha + b" 4 18446744073709551615 18446744073709551615\n"),
        ("no_newline", sha + b" 2 18446744073709551614 1"),
        ("upper_hex", sha.upper() + b" 3 1 2\n"),
        ("bad_short", sha[:39] + b" 3 1 2\n"),
        ("bad_hex", sha[:39] + b"z 3 1 2\n"),
        ("bad_space", sha + b"  3 1 2\n"),
        ("bad_no_space", sha + b" 3 1 2x\n"),
        ("bad_type0", sha + b" 0 1 2\n"),
        ("bad_type5", sha + b" 5 1 2\n"),
        ("bad_empty_offset", sha + b" 3  2\n"),
        ("bad_non_digit", sha + b" 3 x 2\n"),
        ("bad_overflow", sha + b" 3 18446744073709551616 0\n"),
        ("bad_sign", sha + b" 3 -1 2\n"),
        ("bad_trailing", sha + b" 3 1 2 3\n"),
        ("bad_crlf", sha + b" 3 1 2\r\n"),
        ("empty", b""),
        ("only_sha", sha),
    ]
    out = []
    for name, line in cases:
        model = idx_parse_model(line, len(line))
        out.append((name, line, model))
    return out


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
    parser.add_argument("--out", default="build/vectors_refs.inc")
    parser.add_argument("--out-nasm", default="build/vectors_refs_nasm.inc")
    parser.add_argument("--no-git", action="store_true")
    args = parser.parse_args()

    names = name_cases()
    loose = loose_cases()
    short = short_name_cases()
    if args.no_git:
        git_names = []
        git_content = b""
    else:
        git_check_names(names)
        git_content, git_names = git_packed_refs()
    packed = packed_cases(git_content)
    finds = find_cases(packed, git_names)
    idxs = idx_cases()

    gas = ["    // СГЕНЕРИРОВАНО tools/vectors_refs.py — не редактировать",
           "    .section .rodata", "    .align 3"]
    nasm = ["; СГЕНЕРИРОВАНО tools/vectors_refs.py — не редактировать",
            "section .rodata align=8"]

    # --- ref_name_valid ---
    for index, (name, _expected) in enumerate(names):
        emit_bytes(gas, nasm, "rf_nv_%d" % index, name)
    emit_quads(gas, nasm, "rf_nv_tab",
               ["rf_nv_%d, %d, %d" % (index, len(name), expected)
                for index, (name, expected) in enumerate(names)])
    gas.append("rf_nv_count: .quad %d" % len(names))
    nasm.append("rf_nv_count: dq %d" % len(names))

    # --- ref_parse_loose ---
    for index, (_label, data, _code, payload, plen) in enumerate(loose):
        emit_bytes(gas, nasm, "rf_pl_%d" % index, data)
        emit_bytes(gas, nasm, "rf_ple_%d" % index, payload)
    emit_quads(gas, nasm, "rf_pl_tab",
               ["rf_pl_%d, %d, %d, rf_ple_%d, %d"
                % (index, len(data), code, index, plen)
                for index, (_l, data, code, _p, plen) in enumerate(loose)])
    gas.append("rf_pl_count: .quad %d" % len(loose))
    nasm.append("rf_pl_count: dq %d" % len(loose))

    # --- ref_short_name ---
    for index, (name, _model) in enumerate(short):
        emit_bytes(gas, nasm, "rf_sn_%d" % index, name)
    rows = []
    for index, (name, model) in enumerate(short):
        if model is None:
            rows.append("rf_sn_%d, %d, 0, 0, 0" % (index, len(name)))
        else:
            rows.append("rf_sn_%d, %d, 1, %d, %d"
                        % (index, len(name), model[0], model[1]))
    emit_quads(gas, nasm, "rf_sn_tab", rows)
    gas.append("rf_sn_count: .quad %d" % len(short))
    nasm.append("rf_sn_count: dq %d" % len(short))

    # --- refs_next_packed ---
    for index, (_label, content, _recs) in enumerate(packed):
        emit_bytes(gas, nasm, "rf_np_%d" % index, content)
    rows = []
    for index, (_label, content, recs) in enumerate(packed):
        rec_rows = []
        for hex_off, name_off, name_len in recs:
            rec_rows.append("%d, %d, %d" % (hex_off, name_off, name_len))
        label = "rf_nprec_%d" % index
        emit_quads(gas, nasm, label, rec_rows)
        rows.append("rf_np_%d, %d, %d, %s" % (index, len(content), len(recs),
                                              label))
    emit_quads(gas, nasm, "rf_np_tab", rows)
    gas.append("rf_np_count: .quad %d" % len(packed))
    nasm.append("rf_np_count: dq %d" % len(packed))

    # --- refs_find_packed ---
    for index, (_label, content, query, _code, _found) in enumerate(finds):
        emit_bytes(gas, nasm, "rf_fp_%d" % index, content)
        emit_bytes(gas, nasm, "rf_fq_%d" % index, query)
    rows = []
    for index, (_label, content, query, code, found) in enumerate(finds):
        if code == 1:
            hex_off, name_off, name_len = found
        else:
            hex_off, name_off, name_len = 0, 0, 0
        rows.append("rf_fp_%d, %d, rf_fq_%d, %d, %d, %d, %d, %d"
                    % (index, len(content), index, len(query), code,
                       hex_off, name_off, name_len))
    emit_quads(gas, nasm, "rf_find_tab", rows)
    gas.append("rf_find_count: .quad %d" % len(finds))
    nasm.append("rf_find_count: dq %d" % len(finds))

    # --- odb_idx_parse_line ---
    for index, (_label, line, _model) in enumerate(idxs):
        emit_bytes(gas, nasm, "rf_ix_%d" % index, line)
    rows = []
    for index, (_label, line, model) in enumerate(idxs):
        if model is None:
            rows.append("rf_ix_%d, %d, 0, 0, 0, 0" % (index, len(line)))
        else:
            typ, offset, size = model
            rows.append("rf_ix_%d, %d, 1, %d, %d, %d"
                        % (index, len(line), typ, offset, size))
    emit_quads(gas, nasm, "rf_idx_tab", rows)
    gas.append("rf_idx_count: .quad %d" % len(idxs))
    nasm.append("rf_idx_count: dq %d" % len(idxs))

    pathlib.Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    pathlib.Path(args.out).write_text("\n".join(gas) + "\n")
    pathlib.Path(args.out_nasm).write_text("\n".join(nasm) + "\n")
    total = (len(names) + len(loose) + len(short) + len(packed) + len(finds)
             + len(idxs))
    print("refs: %d случаев -> %s, %s" % (total, args.out, args.out_nasm))


if __name__ == "__main__":
    main()
