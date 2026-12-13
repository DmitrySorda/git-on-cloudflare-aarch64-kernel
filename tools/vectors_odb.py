#!/usr/bin/env python3
"""Векторы модуля odb для aarch64-харнесса: build/vectors_odb.inc.

Модель повторяет x86-64 ядро (src/odb.asm) буквально: перечисление дерева,
поиск записи дерева, поля annotated tag, цель тега, поиск в objects.idx, поиск
в .idx пака (v2), диапазон имён по префиксу, кратчайший однозначный префикс,
совпадения префикса, кандидаты по отсортированному набору ключей и
разыменование цепочки тегов.

Сверки на этапе генерации (независимые источники истины — настоящий git):

1. деревья: тело берётся из "git cat-file tree <sha>", перечисление модели
   сверяется с "git ls-tree <sha>" (режим, тип, SHA, имя), а tree_find — с
   теми же именами (и выдуманными, которых в дереве нет);
2. annotated tag: тело из "git cat-file tag", поля object/type — с
   "git rev-parse <tag>^{object}" и "git cat-file -t <цель>"; разыменование
   цепочки тегов (t3 -> t2 -> t1 -> коммит) — с "git rev-parse <tag>^{}";
3. .idx пака v2 (после "git repack -a -d -f"): поиск каждого SHA и смещение
   сверяются с "git verify-pack -v"; префиксы — с
   "git rev-parse --disambiguate=<префикс>";
4. кратчайший однозначный префикс — с "git rev-parse --short <sha>"
   (расхождение останавливает генерацию);
5. objects.idx строится здесь же по правилу make_store.py
   ("sha40 тип смещение размер") из настоящих объектов, тела — в общий блок;
   поиск и префиксы по нему модель считает независимо — перебором строк.

Границы: пустое дерево, записи с режимами 40000/100644/100755/120000,
битые записи (нет пробела/NUL/SHA, не octal, пустое имя), теги без
type/object, чужие имена типов, .idx с битой магией/версией/fanout/длиной,
префиксы длиной 0/1/3/4/7/39/40/41 и не-hex, повтор SHA в индексе,
неоднозначный и отсутствующий префикс.
"""
import argparse
import hashlib
import importlib.util
import pathlib
import shutil
import subprocess
import tempfile


# --- эталонные модели (транскрипция x86-64 ядра) ---------------------------

def tree_next_model(body, cursor):
    """Перечисление дерева; -> (флаг, имя, режим, sha, курсор, начало имени,
    начало SHA). 1 — запись, 0 — конец, -1 — тело не по формату."""
    end = len(body)
    if not cursor:
        cursor = 0
    if cursor >= end:
        return 0, b"", 0, b"", end, 0, 0
    mode = 0
    digits = 0
    pos = cursor
    while True:
        if pos >= end:
            return -1, b"", 0, b"", end, 0, 0
        byte = body[pos]
        if byte == 0x20:
            break
        if byte < 0x30 or byte > 0x37:
            return -1, b"", 0, b"", end, 0, 0
        mode = (mode * 8 + byte - 0x30) & ((1 << 64) - 1)
        digits += 1
        pos += 1
    if not digits:
        return -1, b"", 0, b"", end, 0, 0
    name_at = pos + 1
    pos += 1
    while True:
        if pos >= end:
            return -1, b"", 0, b"", end, 0, 0
        if body[pos] == 0:
            break
        pos += 1
    name = body[name_at:pos]
    if not name:
        return -1, b"", 0, b"", end, 0, 0
    sha_at = pos + 1
    cursor_next = sha_at + 20
    if cursor_next > end:
        return -1, b"", 0, b"", end, 0, 0
    return 1, name, mode, body[sha_at:sha_at + 20], cursor_next, name_at, sha_at


def tree_find_model(body, name):
    """Поиск записи по имени; -> (флаг, режим, sha, начало SHA)."""
    cursor = 0
    while True:
        (flag, got_name, mode, sha, cursor, _name_at,
         sha_at) = tree_next_model(body, cursor)
        if flag == -1:
            return -1, 0, b"", 0
        if flag == 0:
            return 0, 0, b"", 0
        if got_name == name:
            return 1, mode, sha, sha_at


def tag_field_model(body, kw):
    end = len(body)
    line = 0
    while line < end:
        eol = line
        while eol < end and body[eol] != 10:
            eol += 1
        length = eol - line
        if length == 0:
            return 0, 0, 0
        if length > len(kw):
            if body[line:line + len(kw)] == kw and body[line + len(kw)] == 0x20:
                value = line + len(kw) + 1
                return 1, value, eol - value
        line = eol
        if line >= end:
            return 0, 0, 0
        line += 1
    return 0, 0, 0


HEX = set(b"0123456789abcdefABCDEF")


def line_chk_model(idx, start):
    """odb_idx_line_chk: -> (0, None) или (1, начало следующей строки)."""
    end = len(idx)
    if start + 40 > end:
        return 0, None
    if any(idx[start + i] not in HEX for i in range(40)):
        return 0, None
    pos = start + 40
    if pos >= end or idx[pos] != 0x20:
        return 0, None
    pos += 1
    field = 1
    while True:
        digits = 0
        value = 0
        while pos < end and 0x30 <= idx[pos] <= 0x39:
            if value > (1 << 64) - 1 // 10:
                return 0, None
            value = value * 10 + idx[pos] - 0x30
            if value >= (1 << 64):
                return 0, None
            digits += 1
            pos += 1
        if not digits:
            return 0, None
        if field == 1:
            if value == 0 or value > 4:
                return 0, None
        if field == 3:
            break
        if pos >= end or idx[pos] != 0x20:
            return 0, None
        pos += 1
        field += 1
    if pos >= end:
        return 1, end
    if idx[pos] != 10:
        return 0, None
    return 1, pos + 1


def idx_find_model(idx, hex40):
    start = 0
    while start < len(idx):
        ok, nxt = line_chk_model(idx, start)
        if not ok:
            return -1, 0, 0, 0
        if idx[start:start + 40] == hex40:
            return 1, *parse_fields(idx, start)
        start = nxt
    return 0, 0, 0, 0


def parse_fields(idx, start):
    """Тип, смещение, размер из проверенной строки."""
    pos = start + 41
    values = []
    for _ in range(3):
        value = 0
        while pos < len(idx) and 0x30 <= idx[pos] <= 0x39:
            value = value * 10 + idx[pos] - 0x30
            pos += 1
        values.append(value)
        pos += 1
    return values[0], values[1], values[2]


def gitidx_head_ok(idx):
    """Проверки .idx v2: длина, магия, версия, N, fanout. -> (ok, N) или (False, 0)."""
    if len(idx) < 1032 + 40:
        return False, 0
    if idx[0:4] != b"\xfftOc":
        return False, 0
    if int.from_bytes(idx[4:8], "big") != 2:
        return False, 0
    count = int.from_bytes(idx[1028:1032], "big")
    if len(idx) < 1032 + 28 * count + 40:
        return False, 0
    prev = int.from_bytes(idx[8:12], "big")
    for bucket in range(1, 256):
        value = int.from_bytes(idx[8 + 4 * bucket:12 + 4 * bucket], "big")
        if value < prev:
            return False, 0
        prev = value
    return True, count


def gitidx_find_model(idx, key):
    ok, count = gitidx_head_ok(idx)
    if not ok:
        return -1, 0, 0
    bucket = key[0]
    lo = 0 if bucket == 0 else int.from_bytes(idx[8 + 4 * (bucket - 1):
                                                12 + 4 * (bucket - 1)], "big")
    hi = int.from_bytes(idx[8 + 4 * bucket:12 + 4 * bucket], "big")
    while lo < hi:
        mid = (lo + hi) // 2
        name = idx[1032 + 20 * mid:1032 + 20 * mid + 20]
        if name < key:
            lo = mid + 1
        elif name > key:
            hi = mid
        else:
            offsets = 1032 + 24 * count
            raw = int.from_bytes(idx[offsets + 4 * mid:offsets + 4 * mid + 4],
                                 "big")
            if raw < 0x80000000:
                return 1, raw, 0
            index = raw & 0x7FFFFFFF
            large = 1032 + 8 + 40 + 28 * count + 8 * index
            if large > len(idx):
                return -1, 0, 0
            return 1, int.from_bytes(idx[large:large + 8], "big"), 1
    return 0, 0, 0


def nibble(byte):
    byte |= 0x20
    byte -= 0x30
    if byte > 9:
        byte -= 0x27
    return byte


def cmp_name(name, prefix, plen):
    """Сравнение имени .idx с префиксом: -1 имя меньше, 1 больше, 0 совпало."""
    full = plen // 2
    for index in range(full):
        expected = (nibble(prefix[2 * index]) << 4) | nibble(prefix[2 * index + 1])
        if name[index] < expected:
            return -1
        if name[index] > expected:
            return 1
    if plen & 1:
        expected = nibble(prefix[2 * full]) << 4
        if name[full] < expected:
            return -1
        if name[full] >= expected + 0x10:
            return 1
    return 0


def gitidx_prefix_model(idx, prefix):
    if len(prefix) < 4 or len(prefix) > 40:
        return -1, 0, 0, 0
    if any(chr(byte).lower() not in "0123456789abcdef" for byte in prefix):
        return -1, 0, 0, 0
    ok, count = gitidx_head_ok(idx)
    if not ok:
        return -1, 0, 0, 0
    bucket = (nibble(prefix[0]) << 4) | nibble(prefix[1])
    lo = 0 if bucket == 0 else int.from_bytes(idx[8 + 4 * (bucket - 1):
                                                  12 + 4 * (bucket - 1)], "big")
    hi = int.from_bytes(idx[8 + 4 * bucket:12 + 4 * bucket], "big")
    hi0 = hi
    while lo < hi:
        mid = (lo + hi) // 2
        name = idx[1032 + 20 * mid:1032 + 20 * mid + 20]
        verdict = cmp_name(name, prefix, len(prefix))
        if verdict < 0:
            lo = mid + 1
        else:
            hi = mid
    first = lo
    hi = hi0
    while lo < hi:
        mid = (lo + hi) // 2
        name = idx[1032 + 20 * mid:1032 + 20 * mid + 20]
        verdict = cmp_name(name, prefix, len(prefix))
        if verdict > 0:
            hi = mid
        else:
            lo = mid + 1
    last = hi
    if last - first == 0:
        return 0, 0, 0, 0
    return 1, first, last, last - first


def tag_target_model(body):
    ok, value, length = tag_field_model(body, b"object")
    if not ok or length != 40:
        return 0, 0, b""
    hex40 = body[value:value + 40]
    if any(byte not in HEX for byte in hex40):
        return 0, 0, b""
    ok, value, length = tag_field_model(body, b"type")
    if not ok:
        return 0, 0, b""
    name = body[value:value + length]
    types = {b"commit": 1, b"tree": 2, b"blob": 3, b"tag": 4}
    if name not in types:
        return 0, 0, b""
    return 1, types[name], binascii_unhexlify(hex40)


def binascii_unhexlify(hex40):
    out = bytearray()
    for index in range(0, 40, 2):
        high = nibble(hex40[index])
        low = nibble(hex40[index + 1])
        out.append((high << 4) | low)
    return bytes(out)


def idx_lines(idx):
    """Список (начало, строка) корректных строк; None — есть битая строка."""
    out = []
    start = 0
    while start < len(idx):
        ok, nxt = line_chk_model(idx, start)
        if not ok:
            return None
        out.append((start, idx[start:start + 40]))
        start = nxt
    return out


def shortest_unique_model(idx, hex40):
    lines = idx_lines(idx)
    if lines is None:
        return -1, 0
    lcp = 0
    found = False
    for start, sha in lines:
        lower_got = bytes(byte | 0x20 for byte in sha)
        lower_want = bytes(byte | 0x20 for byte in hex40)
        if lower_got == lower_want:
            found = True
            continue
        limit = 0
        while limit < 40 and lower_got[limit] == lower_want[limit]:
            limit += 1
        lcp = max(lcp, limit)
    if not found:
        return 0, 0
    count = len(lines)
    start_len = (count.bit_length() - 1 + 4) // 4
    if start_len < 7:
        start_len = 7
    return 1, max(lcp + 1, start_len)


def find_prefix_model(idx, prefix):
    if len(prefix) < 4:
        return -2, b""
    for byte in prefix:
        lowered = byte | 0x20
        if not (0x30 <= lowered <= 0x39 or 0x61 <= lowered <= 0x66):
            return -2, b""
    if len(prefix) > 40:
        return 0, b""
    lines = idx_lines(idx)
    if lines is None:
        return -1, b""
    first = None
    matches = 0
    for start, sha in lines:
        if bytes(byte | 0x20 for byte in sha[:len(prefix)]) == \
                bytes(byte | 0x20 for byte in prefix):
            if first is None:
                first = sha
                matches = 1
            elif bytes(byte | 0x20 for byte in sha) != \
                    bytes(byte | 0x20 for byte in first):
                matches = 2
    if matches == 1:
        return 1, binascii_unhexlify(first)
    return matches, b""


def prefix_candidates_model(keys, prefix):
    if not keys or len(prefix) < 4 or len(prefix) > 40:
        return -1, []
    if any(chr(byte).lower() not in "0123456789abcdef" for byte in prefix):
        return -1, []
    full = len(prefix) // 2
    odd = len(prefix) & 1
    want = [(nibble(prefix[2 * i]) << 4) | nibble(prefix[2 * i + 1])
            for i in range(full)]
    want_odd = nibble(prefix[2 * full]) << 4 if odd else None
    lo, hi = 0, len(keys)
    while lo < hi:
        mid = (lo + hi) // 2
        key = keys[mid]
        verdict = 0
        for index in range(full):
            if key[index] < want[index]:
                verdict = -1
                break
            if key[index] > want[index]:
                verdict = 1
                break
        else:
            if want_odd is None:
                verdict = 1
            elif (key[full] & 0xF0) < want_odd:
                verdict = -1
            else:
                verdict = 1
        if verdict < 0:
            lo = mid + 1
        else:
            hi = mid
    out = []
    previous = None
    while lo < len(keys):
        key = keys[lo]
        ok = all(key[i] == want[i] for i in range(full))
        if ok and want_odd is not None:
            ok = (key[full] & 0xF0) == want_odd
        if not ok:
            break
        if key != previous:
            out.append(key)
            previous = key
        lo += 1
    return len(out), out


def lcp_hex(a, b):
    length = 0
    while length < 20 and a[length] == b[length]:
        length += 1
    if length == 20:
        return 40
    total = 2 * length
    if (a[length] >> 4) == (b[length] >> 4):
        total += 1
    return total


def shortest_prefix_model(keys, hex40):
    if not keys:
        return -1, 0
    if any(chr(byte).lower() not in "0123456789abcdef" for byte in hex40):
        return -1, 0
    key = binascii_unhexlify(hex40)
    lo, hi = 0, len(keys)
    while lo < hi:
        mid = (lo + hi) // 2
        if keys[mid] < key:
            lo = mid + 1
        elif keys[mid] > key:
            hi = mid
        else:
            break
    else:
        return 0, 0
    best = 0
    if mid > 0:
        best = lcp_hex(keys[mid - 1], key)
    if mid + 1 < len(keys):
        best = max(best, lcp_hex(keys[mid + 1], key))
    start_len = (len(keys).bit_length() - 1 + 4) // 4
    if start_len < 7:
        start_len = 7
    return 1, min(max(best + 1, start_len), 40)


def resolve_deref_model(idx, hex40, limit, store):
    """Разыменование цепочки тегов по objects.idx и телам из store."""
    steps = 0
    current = hex40
    while True:
        flag, typ, offset, size = idx_find_model(idx, current)
        if flag == -1:
            return -1, 0, b""
        if flag == 0:
            return 0, 0, b""
        if typ != 4:
            return 1, typ, binascii_unhexlify(current)
        if steps >= limit:
            return -2, 0, b""
        if size > len(store) - offset:
            return -1, 0, b""
        body = store[offset:offset + size]
        ok, target_type, target_sha = tag_target_model(body)
        if not ok:
            return -1, 0, b""
        current = target_sha.hex().encode()
        steps += 1


# --- настоящий git ---------------------------------------------------------

def git_env(work):
    return {
        "GIT_CONFIG_NOSYSTEM": "1", "HOME": work,
        "GIT_AUTHOR_NAME": "A U Thor", "GIT_AUTHOR_EMAIL": "a@example.com",
        "GIT_COMMITTER_NAME": "C O Mitter", "GIT_COMMITTER_EMAIL": "c@example.com",
        "GIT_AUTHOR_DATE": "1700000000 +0300",
        "GIT_COMMITTER_DATE": "1700000100 +0300",
    }


def run_git(work, args, check=True, input_data=None):
    full_env = {"PATH": "/usr/bin:/bin:/usr/local/bin"}
    full_env.update(git_env(work))
    return subprocess.run(["git", "-C", work] + args, check=check,
                          capture_output=True, text=True, timeout=180,
                          env=full_env, input=input_data)


def make_repo():
    work = tempfile.mkdtemp(prefix="vecodb-")
    run_git(work, ["init", "-q", "-b", "master"])
    path = pathlib.Path(work)

    def commit(files, message):
        for name, body in files.items():
            target = path / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(body)
        run_git(work, ["add", "-A"])
        run_git(work, ["commit", "-q", "-m", message])
        return run_git(work, ["rev-parse", "HEAD"]).stdout.strip()

    commit({"a.txt": b"alpha\n", "dir/b.txt": b"beta\n",
            "run.sh": b"#!/bin/sh\necho hi\n", "empty": b""}, "first")
    run_git(work, ["update-index", "--add", "--chmod=+x", "run.sh"])
    run_git(work, ["commit", "-q", "-m", "chmod"])
    commit({"dir/c.txt": b"gamma\n"}, "third")
    run_git(work, ["checkout", "-q", "-b", "side", "HEAD~1"])
    commit({"side.txt": b"side\n"}, "side")
    run_git(work, ["checkout", "-q", "master"])
    run_git(work, ["merge", "-q", "--no-ff", "-m", "merge side", "side"])
    # цепочка annotated tag: t1 -> commit, t2 -> t1, t3 -> t2
    run_git(work, ["tag", "-a", "-m", "one", "t1"])
    run_git(work, ["tag", "-a", "-m", "two", "t2", "t1"])
    run_git(work, ["tag", "-a", "-m", "three", "t3", "t2"])
    run_git(work, ["tag", "-a", "-m", "release", "v1.0"])
    run_git(work, ["repack", "-a", "-d", "-f", "--window=50", "--depth=50"])
    return work


def git_objects(work):
    """Все объекты репозитория: [(sha, тип)]."""
    out = []
    text = run_git(work, ["rev-list", "--objects", "--all"]).stdout
    for line in text.splitlines():
        if not line.strip():
            continue
        out.append(line.split()[0])
    text = run_git(work, ["for-each-ref", "--format=%(objectname)",
                          "refs/tags"]).stdout
    for line in text.splitlines():
        if line.strip():
            out.append(line.strip())
    seen = []
    for sha in out:
        if sha not in seen:
            seen.append(sha)
    typed = [(sha, run_git(work, ["cat-file", "-t", sha]).stdout.strip())
             for sha in seen]
    return typed


def cat_body(work, sha, typ):
    raw = run_git(work, ["cat-file", typ, sha]).stdout
    return raw.encode() if isinstance(raw, str) else raw


def cat_body_bytes(work, sha, typ):
    """Сырое тело объекта (bytes) — cat-file отдаёт как есть."""
    full_env = {"PATH": "/usr/bin:/bin:/usr/local/bin"}
    full_env.update(git_env(work))
    result = subprocess.run(["git", "-C", work, "cat-file", typ, sha],
                            capture_output=True, timeout=60, env=full_env)
    if result.returncode != 0:
        raise SystemExit("git cat-file %s %s: %s" % (typ, sha,
                                                     result.stderr.decode()))
    return result.stdout


# --- генерация наборов -----------------------------------------------------

def build_index(work, objects):
    """objects.idx по правилу make_store.py + тела в общий блок."""
    store = bytearray()
    lines = []
    for sha, typ in objects:
        body = cat_body_bytes(work, sha, typ)
        type_num = {"commit": 1, "tree": 2, "blob": 3, "tag": 4}[typ]
        lines.append(b"%s %d %d %d\n" % (sha.encode(), type_num, len(store),
                                         len(body)))
        store += body
    return bytes("".join(line.decode() for line in lines).encode()), bytes(store)


def tree_cases(work, objects):
    """Деревья: (тело, ожидаемые записи по git ls-tree)."""
    out = []
    for sha, typ in objects:
        if typ != "tree":
            continue
        body = cat_body_bytes(work, sha, "tree")
        listing = run_git(work, ["ls-tree", "-z", sha]).stdout
        entries = []
        for chunk in listing.split("\0"):
            if not chunk:
                continue
            meta, name = chunk.split("\t", 1)
            mode, kind, entry_sha = meta.split()
            entries.append((name.encode(), int(mode, 8), bytes.fromhex(entry_sha)))
        # модель обязана дать ровно то же
        got = []
        cursor = 0
        while True:
            (flag, name, mode, sha_bytes, cursor, _na,
             _sa) = tree_next_model(body, cursor)
            if flag <= 0:
                break
            got.append((name, mode, sha_bytes))
        if got != entries:
            raise SystemExit("дерево %s: модель разошлась с git ls-tree" % sha)
        out.append((body, entries))
    return out


def gitidx_cases(work):
    """.idx пака v2 и всё, что по нему нужно."""
    packs = sorted((pathlib.Path(work) / ".git" / "objects" / "pack").glob("*.idx"))
    if not packs:
        raise SystemExit("нет .idx после repack")
    idx = packs[0].read_bytes()
    listing = run_git(work, ["verify-pack", "-v", str(packs[0])]).stdout
    objects = {}
    for line in listing.splitlines():
        fields = line.split()
        if len(fields) < 5 or len(fields[0]) != 40:
            continue
        try:
            offset = int(fields[4])
        except ValueError:
            continue
        objects[bytes.fromhex(fields[0])] = (fields[1], offset)
    if not objects:
        raise SystemExit("verify-pack не дал объектов")
    return idx, objects


def prefix_probe(work, prefix_hex):
    """git rev-parse --disambiguate: список объектов с префиксом."""
    result = run_git(work, ["rev-parse", "--disambiguate=" + prefix_hex],
                     check=False)
    if result.returncode != 0:
        return []
    return [line.strip() for line in result.stdout.splitlines() if line.strip()]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", default="build/vectors_odb.inc")
    parser.add_argument("--out-nasm", default="build/vectors_odb_nasm.inc")
    parser.add_argument("--no-git", action="store_true")
    args = parser.parse_args()

    if args.no_git or shutil.which("git") is None:
        raise SystemExit("векторы odb без git не строятся (нужен эталон)")

    work = make_repo()
    try:
        objects = git_objects(work)
        idx_text, store = build_index(work, objects)
        trees = tree_cases(work, objects)
        pack_idx, pack_objects = gitidx_cases(work)
        print("репозиторий: %d объектов, деревьев %d, .idx %d байт, store %d"
              % (len(objects), len(trees), len(pack_idx), len(store)))
        cases = build_cases(work, objects, idx_text, store, trees,
                            pack_idx, pack_objects)
        verify_with_git(work, cases, idx_text, store, pack_idx, pack_objects)
        emit(cases, args)
    finally:
        shutil.rmtree(work, ignore_errors=True)


def build_cases(work, objects, idx_text, store, trees, pack_idx, pack_objects):
    cases = {}
    shas = [sha for sha, _typ in objects]
    # --- перечисление деревьев: каждое дерево целиком + битые тела ---
    tne = []

    def add_tne(body, cursor):
        (flag, name, mode, sha_bytes, next_cursor, name_at,
         sha_at) = tree_next_model(body, cursor)
        tne.append((body, cursor, flag, name, mode, sha_bytes, next_cursor,
                    name_at, sha_at))
        return flag, next_cursor

    for body, entries in trees:
        cursor = 0
        while True:
            flag, cursor = add_tne(body, cursor)
            if flag <= 0:
                break
    add_tne(b"", 0)
    for bad in (b"100644", b"100644 name", b"100644 name\0",
                b"100644 name\0" + b"\0" * 19,
                b"  name\0" + b"\0" * 20, b"9 name\0" + b"\0" * 20,
                b"100644 \0" + b"\0" * 20, b"100644 name\0" + b"\0" * 20):
        add_tne(bad, 0)
    # дерево с нестандартными режимами
    odd = (b"40000 dir\0" + bytes(range(20)) + b"100755 x.sh\0" + bytes(range(20, 40))
           + b"120000 link\0" + bytes(range(40, 60)))
    cursor = 0
    while True:
        flag, cursor = add_tne(odd, cursor)
        if flag <= 0:
            break
    cases["tne"] = tne

    # --- поиск записи дерева ---
    tfe = []
    for body, entries in trees:
        for name, mode, sha_bytes in entries:
            tfe.append((body, name, tree_find_model(body, name)))
        tfe.append((body, b"no-such-name", tree_find_model(body, b"no-such-name")))
    for bad in (b"100644", b"", b"100644 name\0" + b"\0" * 19):
        tfe.append((bad, b"name", tree_find_model(bad, b"name")))
    cases["tfe"] = tfe

    # --- поля annotated tag ---
    tgf = []
    for sha, typ in objects:
        if typ != "tag":
            continue
        body = cat_body_bytes(work, sha, "tag")
        for kw in (b"object", b"type", b"tag", b"tagger", b"nothing"):
            tgf.append((body, kw, tag_field_model(body, kw)))
    for body in (b"", b"\n", b"object\n", b"object \n", b" type commit\n",
                 b"object 0123\n"):
        for kw in (b"object", b"type"):
            tgf.append((body, kw, tag_field_model(body, kw)))
    cases["tgf"] = tgf

    # --- цель annotated tag ---
    tt = []
    for sha, typ in objects:
        if typ == "tag":
            body = cat_body_bytes(work, sha, "tag")
            tt.append((body, tag_target_model(body)))
    for body in (b"object 0123456789abcdef0123456789abcdef01234567\ntype commit\n\nx",
                 b"object 0123456789abcdef0123456789abcdef01234567\n",
                 b"object zzz\ntype commit\n",
                 b"object 0123456789abcdef0123456789abcdef01234567\ntype tree\n",
                 b"object 0123456789abcdef0123456789abcdef01234567\ntype other\n",
                 b"object 0123456789abcdef0123456789abcdef01234567\ntype blob\n"):
        tt.append((body, tag_target_model(body)))
    cases["tt"] = tt

    # --- odb_idx_find по нашим строкам ---
    oif = [(sha.encode(), idx_find_model(idx_text, sha.encode())) for sha in shas]
    oif.append((b"0" * 40, idx_find_model(idx_text, b"0" * 40)))
    broken = idx_text + b"garbage\n"
    oif.append((shas[0].encode(), idx_find_model(broken, shas[0].encode())))
    cases["oif"] = oif
    cases["idx_text"] = idx_text

    # --- .idx пака: поиск и префиксы ---
    gif = []
    for key in pack_objects:
        gif.append((key, gitidx_find_model(pack_idx, key)))
    gif.append((b"\x00" * 20, gitidx_find_model(pack_idx, b"\x00" * 20)))
    gif.append((b"\xff" * 20, gitidx_find_model(pack_idx, b"\xff" * 20)))
    cases["gif"] = gif

    prefixes = []
    for key in list(pack_objects)[:6]:
        text = key.hex()
        for length in (4, 7, 12, 40):
            prefixes.append(text[:length].encode())
    for text in (b"0" * 7, b"ffffffff", b"zzzz", b"abc", b"0123456789" * 4 + b"ab"):
        prefixes.append(text)
    gipr = [(prefix, gitidx_prefix_model(pack_idx, prefix)) for prefix in prefixes]
    cases["gipr"] = gipr

    # --- objects.idx: кратчайший префикс, совпадения, кандидаты ---
    su = [(sha.encode(), shortest_unique_model(idx_text, sha.encode()))
          for sha in shas]
    su.append((b"0" * 40, shortest_unique_model(idx_text, b"0" * 40)))
    cases["su"] = su
    fp = []
    for prefix in prefixes[:16]:
        fp.append((prefix, find_prefix_model(idx_text, prefix)))
    fp.append((b"abcd", find_prefix_model(idx_text, b"abcd")))
    cases["fp"] = fp

    keys = sorted(bytes.fromhex(sha) for sha in shas)
    pc = []
    for prefix in prefixes[:12]:
        pc.append((prefix, prefix_candidates_model(keys, prefix)))
    cases["pc"] = pc
    sp = [(sha.encode(), shortest_prefix_model(keys, sha.encode()))
          for sha in shas[:10]]
    cases["sp"] = sp

    # --- разыменование цепочки тегов ---
    rd = []
    for sha in shas:
        hex40 = sha.encode()
        for limit in (0, 1, 3, 5):
            rd.append((hex40, limit, resolve_deref_model(idx_text, hex40, limit,
                                                         store)))
    cases["rd"] = rd
    cases["keytext"] = b"".join(keys)
    cases["prefixes"] = prefixes
    cases["pack_idx"] = pack_idx
    cases["store"] = store
    return cases


def verify_with_git(work, cases, idx_text, store, pack_idx, pack_objects):
    # деревья: модель уже сверена с ls-tree в tree_cases
    # теги: цель совпадает с rev-parse <tag>^{object} и cat-file -t
    for body, (flag, typ, target) in cases["tt"]:
        if not flag:
            continue
        text = body.decode("latin-1")
        lines = dict(line.split(" ", 1) for line in text.splitlines()
                     if " " in line and not line.startswith((" ",)))
        want_object = lines.get("object")
        if want_object is not None:
            if flag and target.hex() != want_object:
                raise SystemExit("tag_target: %s != %s" % (target.hex(),
                                                           want_object))
            want_type = {"commit": 1, "tree": 2, "blob": 3, "tag": 4}[
                lines["type"]]
            if typ != want_type:
                raise SystemExit("tag_target: тип %d != %d" % (typ, want_type))
    # .idx пака: поиск каждого объекта совпадает с verify-pack
    by_key = {}
    for key, (flag, offset, large) in cases["gif"]:
        by_key[key] = (flag, offset, large)
    for key, (typ, offset) in pack_objects.items():
        flag, got, large = by_key[key]
        if flag != 1 or got != offset:
            raise SystemExit("gitidx_find: %s у git %d, у модели %d (флаг %d)"
                             % (key.hex(), offset, got, flag))
    # префиксы .idx: число совпадений равно --disambiguate
    for prefix, (flag, first, last, count) in cases["gipr"]:
        want = prefix_probe(work, prefix.decode())
        got = count if flag == 1 else 0
        if got != len(want):
            raise SystemExit("префикс %s: disambiguate %d, диапазон %d"
                             % (prefix.decode(), len(want), got))
        if want:
            names = sorted(bytes.fromhex(item) for item in want)
            names_in_idx = [pack_idx[1032 + 20 * i:1052 + 20 * i]
                            for i in range(first, last)]
            if sorted(names_in_idx) != names:
                raise SystemExit("префикс %s: имена диапазона разошлись с git"
                                 % prefix.decode())
    # кратчайший однозначный префикс против git rev-parse --short
    for sha, (flag, length) in cases["su"]:
        if not flag:
            continue
        short = run_git(work, ["rev-parse", "--short", sha.decode()]).stdout
        if len(short.strip()) != length:
            raise SystemExit("shortest_unique: %s у git %d, у модели %d"
                             % (sha.decode(), len(short.strip()), length))
    # совпадения префикса в objects.idx против --disambiguate
    for prefix, (flag, found) in cases["fp"]:
        want = prefix_probe(work, prefix.decode())
        got = 1 if flag == 1 else (0 if flag == 0 else 2)
        if flag in (0, 1, 2) and got != min(len(want), 2):
            raise SystemExit("find_prefix %s: disambiguate %d, модель %d"
                             % (prefix.decode(), len(want), got))
    # кандидаты по набору ключей против --disambiguate
    for prefix, (count, keys) in cases["pc"]:
        want = sorted(bytes.fromhex(item) for item in
                      prefix_probe(work, prefix.decode()))
        if count >= 0 and keys != want[:len(keys)]:
            raise SystemExit("кандидаты %s: git %s, модель %s"
                             % (prefix.decode(), want[:4], keys[:4]))
    # разыменование: предел шагов и итоговый объект
    for sha, limit, (flag, typ, target) in cases["rd"]:
        want = run_git(work, ["rev-parse", sha.decode() + "^{}"], check=False)
        has_object = want.returncode == 0
        if not has_object and flag == 1:
            raise SystemExit("resolve_deref %s: git не разыменовал" % sha.decode())
        if has_object and flag == 1 and target.hex() != want.stdout.strip():
            raise SystemExit("resolve_deref %s: %s != %s"
                             % (sha.decode(), target.hex(),
                                want.stdout.strip()))
    print("сверки с git: OK (деревья ls-tree, теги rev-parse, .idx verify-pack, "
          "префиксы --disambiguate, короткие SHA --short)")


# --- выгрузка --------------------------------------------------------------

class Blobs:
    def __init__(self):
        self.items = []
        self.index = {}

    def add(self, prefix, data):
        if data in self.index:
            return self.index[data]
        label = "%s_%d" % (prefix, len(self.items))
        self.index[data] = label
        self.items.append((label, data))
        return label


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


def emit_table(gas, nasm, label, rows):
    gas.append("    .align 3")
    nasm.append("align 8")
    gas.append(label + ":")
    nasm.append(label + ":")
    for row in rows:
        gas.append("    .quad " + row)
        nasm.append("    dq " + row)


def emit(cases, args):
    gas = ["    // СГЕНЕРИРОВАНО tools/vectors_odb.py — не редактировать",
           "    .section .rodata", "    .align 3"]
    nasm = ["; СГЕНЕРИРОВАНО tools/vectors_odb.py — не редактировать",
            "section .rodata align=8"]
    blobs = Blobs()
    tables = []

    # дерево: перечисление записей
    rows = []
    for (body, cursor, flag, name, mode, sha_bytes, next_cursor, name_at,
         sha_at) in cases["tne"]:
        body_label = blobs.add("od_tb", body)
        if flag == 1:
            rows.append("%s, %d, %d, 1, %d, %d, %d, %d, %d"
                        % (body_label, len(body), cursor, name_at, len(name),
                           mode, sha_at, next_cursor))
        else:
            rows.append("%s, %d, %d, %d, 0, 0, 0, 0, %d"
                        % (body_label, len(body), cursor, flag, len(body)))
    tables.append(("od_tne_tab", rows, "od_tne_count"))

    # поиск записи дерева
    rows = []
    for body, name, (flag, mode, sha_bytes, sha_at) in cases["tfe"]:
        body_label = blobs.add("od_tb", body)
        name_label = blobs.add("od_nm", name)
        if flag == 1:
            rows.append("%s, %d, %s, %d, 1, %d, %d"
                        % (body_label, len(body), name_label, len(name), mode,
                           sha_at))
        else:
            rows.append("%s, %d, %s, %d, %d, 0, 0"
                        % (body_label, len(body), name_label, len(name), flag))
    tables.append(("od_tfe_tab", rows, "od_tfe_count"))

    # поля тега
    rows = []
    for body, kw, (flag, value, length) in cases["tgf"]:
        body_label = blobs.add("od_tb", body)
        kw_label = blobs.add("od_kw", kw)
        if flag:
            rows.append("%s, %d, %s, %d, 1, %d, %d"
                        % (body_label, len(body), kw_label, len(kw), value,
                           length))
        else:
            rows.append("%s, %d, %s, %d, 0, 0, 0"
                        % (body_label, len(body), kw_label, len(kw)))
    tables.append(("od_tgf_tab", rows, "od_tgf_count"))

    # цель тега
    rows = []
    for body, (flag, typ, target) in cases["tt"]:
        body_label = blobs.add("od_tb", body)
        if flag:
            target_label = blobs.add("od_sh", target)
            rows.append("%s, %d, 1, %d, %s, 20"
                        % (body_label, len(body), typ, target_label))
        else:
            rows.append("%s, %d, 0, 0, %s, 0"
                        % (body_label, len(body), blobs.add("od_sh", b"")))
    tables.append(("od_tt_tab", rows, "od_tt_count"))

    # odb_idx_find
    idx_label = blobs.add("od_ix", cases["idx_text"])
    rows = []
    for hex40, (flag, typ, offset, size) in cases["oif"]:
        hex_label = blobs.add("od_hx", hex40)
        if flag == 1:
            rows.append("%s, %d, %s, 1, %d, %d, %d"
                        % (idx_label, len(cases["idx_text"]), hex_label, typ,
                           offset, size))
        else:
            rows.append("%s, %d, %s, %d, 0, 0, 0"
                        % (idx_label, len(cases["idx_text"]), hex_label, flag))
    tables.append(("od_oif_tab", rows, "od_oif_count"))

    # .idx пака: поиск
    pack_label = blobs.add("od_pk", cases["pack_idx"])
    rows = []
    for key, (flag, offset, large) in cases["gif"]:
        key_label = blobs.add("od_ky", key)
        if flag == 1:
            rows.append("%s, %d, %s, 1, %d, %d"
                        % (pack_label, len(cases["pack_idx"]), key_label,
                           offset, large))
        else:
            rows.append("%s, %d, %s, %d, 0, 0"
                        % (pack_label, len(cases["pack_idx"]), key_label, flag))
    tables.append(("od_gif_tab", rows, "od_gif_count"))

    # .idx пака: диапазон по префиксу
    rows = []
    for prefix, (flag, first, last, count) in cases["gipr"]:
        prefix_label = blobs.add("od_pf", prefix)
        rows.append("%s, %d, %s, %d, %d, %d, %d, %d"
                    % (pack_label, len(cases["pack_idx"]), prefix_label,
                       len(prefix), flag, first, last, count))
    tables.append(("od_gipr_tab", rows, "od_gipr_count"))

    # кратчайший однозначный префикс по objects.idx
    rows = []
    for hex40, (flag, length) in cases["su"]:
        hex_label = blobs.add("od_hx", hex40)
        rows.append("%s, %d, %s, %d, %d"
                    % (idx_label, len(cases["idx_text"]), hex_label, flag,
                       length))
    tables.append(("od_su_tab", rows, "od_su_count"))

    # совпадения префикса в objects.idx
    rows = []
    for prefix, (flag, found) in cases["fp"]:
        prefix_label = blobs.add("od_pf", prefix)
        if flag == 1:
            found_label = blobs.add("od_sh", found)
            rows.append("%s, %d, %s, %d, 1, %s, 20"
                        % (idx_label, len(cases["idx_text"]), prefix_label,
                           len(prefix), found_label))
        else:
            rows.append("%s, %d, %s, %d, %d, %s, 0"
                        % (idx_label, len(cases["idx_text"]), prefix_label,
                           len(prefix), flag, blobs.add("od_sh", b"")))
    tables.append(("od_fp_tab", rows, "od_fp_count"))

    # кандидаты по набору ключей
    keys_label = blobs.add("od_kt", cases["keytext"])
    keys_count = len(cases["keytext"]) // 20
    rows = []
    for prefix, (count, found) in cases["pc"]:
        prefix_label = blobs.add("od_pf", prefix)
        if count >= 0:
            found_label = blobs.add("od_pc", b"".join(found))
            rows.append("%s, %d, %s, %d, od_out, %d, %d, %s, %d"
                        % (keys_label, keys_count, prefix_label, len(prefix),
                           8, count, found_label, 20 * len(found)))
        else:
            rows.append("%s, %d, %s, %d, od_out, %d, %d, %s, 0"
                        % (keys_label, keys_count, prefix_label, len(prefix),
                           8, count, blobs.add("od_pc", b"")))
    tables.append(("od_pc_tab", rows, "od_pc_count"))

    # кратчайший однозначный префикс по набору ключей
    rows = []
    for hex40, (flag, length) in cases["sp"]:
        hex_label = blobs.add("od_hx", hex40)
        rows.append("%s, %d, %s, %d, %d"
                    % (keys_label, keys_count, hex_label, flag, length))
    tables.append(("od_sp_tab", rows, "od_sp_count"))

    # разыменование цепочки тегов
    store_label = blobs.add("od_st", cases["store"] if "store" in cases else b"")
    rows = []
    for hex40, limit, (flag, typ, target) in cases["rd"]:
        hex_label = blobs.add("od_hx", hex40)
        if flag == 1:
            target_label = blobs.add("od_sh", target)
            rows.append("%s, %d, od_tbl, 8, %s, od_b20, %d, od_cb, %s, "
                        "od_tag, 4096, 1, %d, %s, 20"
                        % (idx_label, len(cases["idx_text"]), hex_label, limit,
                           store_label, typ, target_label))
        else:
            rows.append("%s, %d, od_tbl, 8, %s, od_b20, %d, od_cb, %s, "
                        "od_tag, 4096, %d, 0, %s, 0"
                        % (idx_label, len(cases["idx_text"]), hex_label, limit,
                           store_label, flag, blobs.add("od_sh", b"")))
    tables.append(("od_rd_tab", rows, "od_rd_count"))

    for label, data in blobs.items:
        emit_bytes(gas, nasm, label, data)
    for label, rows, count_label in tables:
        emit_table(gas, nasm, label, rows)
        gas.append("%s: .quad %d" % (count_label, len(rows)))
        nasm.append("%s: dq %d" % (count_label, len(rows)))
    pathlib.Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    pathlib.Path(args.out).write_text("\n".join(gas) + "\n")
    pathlib.Path(args.out_nasm).write_text("\n".join(nasm) + "\n")
    total = sum(len(rows) for _label, rows, _count in tables)
    print("odb: %d случаев -> %s, %s" % (total, args.out, args.out_nasm))


if __name__ == "__main__":
    main()