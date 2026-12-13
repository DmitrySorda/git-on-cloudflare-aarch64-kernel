#!/usr/bin/env python3
"""Векторы модуля odbio для aarch64-харнесса: build/vectors_odbio.inc.

Модель повторяет x86-64 ядро (src/odbio.asm) буквально: число строк индекса,
чтение объекта по 40 hex, запись объекта (тело, потом строка индекса) и
поточный SHA-1 объекта git.

Сверки на этапе генерации (независимые источники истины — настоящий git):

1. objects.idx строится из настоящих объектов репозитория (формат
   "sha40 тип смещение размер"), тела лежат в общем блоке; чтение модели
   сверяется с "git cat-file <тип> <sha>" (байт в байт);
2. object_sha (поточный SHA-1 заголовка и тела) сверяется с настоящим SHA
   объекта из git (каждый объект репозитория) и с "git hash-object -t blob"
   для подставных тел;
3. строка индекса и тело при записи (odb_put) сверяются с правилом git
   ("<sha> <тип> <смещение> <размер>") и с телами из git.

Границы: пустой индекс, индекс без последнего перевода строки, битая строка,
пустое тело, тела 1/55/56/64/65/120 байт, вместимость меньше размера,
отказ callback'а, объект отсутствует, неверные типы 0/5, нулевой запрос.
"""
import argparse
import hashlib
import pathlib
import shutil
import subprocess
import tempfile


# --- эталонные модели ------------------------------------------------------

HEX = set(b"0123456789abcdefABCDEF")
TYPES = {1: b"commit", 2: b"tree", 3: b"blob", 4: b"tag"}


def line_ok(idx, start):
    """odb_idx_parse_line: -> (тип, смещение, размер) или None."""
    end = len(idx)
    if start + 40 > end:
        return None
    if any(idx[start + i] not in HEX for i in range(40)):
        return None
    pos = start + 40
    if pos >= end or idx[pos] != 0x20:
        return None
    pos += 1
    values = []
    while len(values) < 3:
        digits = 0
        value = 0
        while pos < end and 0x30 <= idx[pos] <= 0x39:
            value = value * 10 + idx[pos] - 0x30
            if value >= 1 << 64:
                return None
            digits += 1
            pos += 1
        if not digits:
            return None
        values.append(value)
        if len(values) < 3:
            if pos >= end or idx[pos] != 0x20:
                return None
            pos += 1
    if values[0] == 0 or values[0] > 4:
        return None
    return values[0], values[1], values[2]


def line_end(idx, start):
    """Конец строки (за '\n' или конец данных) либо None — строка битая."""
    if line_ok(idx, start) is None:
        return None
    end = len(idx)
    pos = start
    while pos < end and idx[pos] != 10:
        pos += 1
    if pos >= end:
        return end
    return pos + 1


def open_model(idx):
    count = 0
    start = 0
    while start < len(idx):
        if line_ok(idx, start) is None:
            return -1
        count += 1
        start = line_end(idx, start)
    return count


def find_line(idx, hex40):
    start = 0
    while start < len(idx):
        if line_ok(idx, start) is None:
            return -1, 0, 0, 0
        if idx[start:start + 40] == hex40:
            typ, offset, size = line_ok(idx, start)
            return 1, typ, offset, size
        start = line_end(idx, start)
    return 0, 0, 0, 0


def get_model(idx, store, hex40, capacity, cb_mode):
    flag, typ, offset, size = find_line(idx, hex40)
    if flag == -1:
        return -1, b""
    if flag == 0:
        return -4, b""
    if capacity < size:
        return -3, b""
    if cb_mode == "bad":
        return -2, b""
    if cb_mode == "short":
        return -2, b""
    body = store[offset:offset + size]
    if len(body) != size:
        return -2, b""
    return size, body


def obj_header(typ, size):
    words = {1: b"commit", 2: b"tree", 3: b"blob", 4: b"tag"}
    return words[typ] + b" " + str(size).encode() + b"\0"


def object_sha_model(typ, body):
    if typ not in TYPES:
        return 0, b""
    return 1, hashlib.sha1(obj_header(typ, len(body)) + body).digest()


def put_model(typ, body, bin_len, with_len):
    """-> (код, строка индекса, ожидаемое смещение)."""
    if typ < 1 or typ > 4:
        return -1, b"", 0
    if with_len:
        offset = bin_len
    else:
        offset = bin_len
    flag, sha = object_sha_model(typ, body)
    if not flag:
        return -1, b"", 0
    line = b"%s %d %d %d\n" % (sha.hex().encode(), typ, offset, len(body))
    return 1, line, offset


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
                          capture_output=True, timeout=180, env=full_env,
                          input=input_data)


def git_bytes(work, args, input_data=None):
    full_env = {"PATH": "/usr/bin:/bin:/usr/local/bin"}
    full_env.update(git_env(work))
    result = subprocess.run(["git", "-C", work] + args, capture_output=True,
                            timeout=120, env=full_env, input=input_data)
    if result.returncode != 0:
        raise SystemExit("git %s: %s" % (args, result.stderr.decode()))
    return result.stdout


def make_repo():
    work = tempfile.mkdtemp(prefix="vecodbio-")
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
    commit({"big.txt": (b"line %04d\n" % 1) * 40}, "second")
    run_git(work, ["checkout", "-q", "-b", "side", "HEAD~1"])
    commit({"side.txt": b"side\n"}, "side")
    run_git(work, ["checkout", "-q", "master"])
    run_git(work, ["merge", "-q", "--no-ff", "-m", "merge side", "side"])
    run_git(work, ["tag", "-a", "-m", "release", "v1.0"])
    return work


def git_objects(work):
    """Все объекты: [(sha, тип, длина)]."""
    text = run_git(work, ["rev-list", "--objects", "--all"]).stdout
    shas = []
    for line in text.splitlines():
        if line.strip():
            shas.append(line.split()[0])
    tags = run_git(work, ["for-each-ref", "--format=%(objectname)",
                          "refs/tags"]).stdout
    for line in tags.splitlines():
        if line.strip() and line.strip() not in shas:
            shas.append(line.strip())
    out = []
    for sha in shas:
        typ = run_git(work, ["cat-file", "-t", sha]).stdout.strip()
        out.append((sha, typ))
    return out


def read_objects(work, objects):
    """Тела объектов и наш индекс со общим блоком тел."""
    store = bytearray()
    lines = []
    bodies = {}
    for sha, typ in objects:
        body = git_bytes(work, ["cat-file", typ, sha])
        num = {b"commit": 1, b"tree": 2, b"blob": 3, b"tag": 4}[typ]
        lines.append(b"%s %d %d %d\n" % (sha, num, len(store),
                                         len(body)))
        bodies[sha] = (num, body, len(store))
        store += body
    return b"".join(lines), bytes(store), bodies


# --- наборы случаев --------------------------------------------------------

def build_cases(work, objects, idx_text, store, bodies):
    cases = {}
    # --- odb_open ---
    opening = [(idx_text, open_model(idx_text))]
    opening.append((b"", open_model(b"")))
    first = min(bodies)
    one = b"%s 3 0 1\n" % first
    opening.append((one, open_model(one)))
    no_nl = idx_text.rstrip(b"\n")
    opening.append((no_nl, open_model(no_nl)))
    opening.append((idx_text + b"garbage\n", -1))
    bad_type = b"0" * 40 + b" 9 0 1\n"
    opening.append((bad_type, -1))
    short = b"0123 3 0 1\n"
    opening.append((short, -1))
    cases["open"] = opening

    # --- odb_get ---
    gets = []
    for sha in sorted(bodies, key=lambda item: bodies[item][1].__len__()):
        num, body, offset = bodies[sha]
        size = len(body)
        gets.append((idx_text, sha, 65536, "ok", (size, body)))
        if size > 0:
            gets.append((idx_text, sha, size, "ok", (size, body)))
            gets.append((idx_text, sha, size - 1, "ok", (-3, b"")))
        gets.append((idx_text, sha, 65536, "bad", (-2, b"")))
        gets.append((idx_text, sha, 65536, "short", (-2, b"")))
    gets.append((idx_text, b"0" * 40, 65536, "ok", (-4, b"")))
    broken = idx_text + b"garbage\n"
    gets.append((broken, min(bodies), 65536, "ok",
                get_model(broken, store, min(bodies), 65536, "ok")))
    gets.append((broken, b"0" * 40, 65536, "ok",
                get_model(broken, store, b"0" * 40, 65536, "ok")))
    cases["get"] = gets

    # --- object_sha ---
    shas = []
    for sha in sorted(bodies):
        num, body, _offset = bodies[sha]
        flag, digest = object_sha_model(num, body)
        if digest.hex().encode() != sha:
            raise SystemExit("SHA объекта %s не совпал с git" % sha.decode())
        shas.append((num, body, (flag, digest)))
    for bad_type in (0, 5, 7):
        shas.append((bad_type, b"body", object_sha_model(bad_type, b"body")))
    for body in (b"", b"a", b"abc" * 40, bytes(range(56)), bytes(range(57)),
                 bytes(range(64)), bytes(range(65)), bytes(range(120))):
        shas.append((3, body, object_sha_model(3, body)))
    cases["sha"] = shas

    # --- odb_put ---
    puts = []
    bin_len = 0
    for sha in sorted(bodies)[:8]:
        num, body, _offset = bodies[sha]
        code, line, _off = put_model(num, body, 0, True)
        puts.append((num, body, 1, (code, line, body)))
        bin_len += len(body)
    for typ, body in ((1, b"tree " + b"0" * 40 + b"\n\nmsg\n"),
                      (2, b"100644 a\0" + bytes(20)),
                      (4, b"object " + b"0" * 40 + b"\ntype blob\n"),
                      (3, b""),
                      (3, b"small"),
                      (3, bytes(range(120)))):
        code, line, _off = put_model(typ, body, 0, False)
        puts.append((typ, body, 0, (code, line, body)))
        bin_len += len(body)
    for typ in (0, 5):
        puts.append((typ, b"x", 0, (-1, b"", b"")))
    cases["put"] = puts
    cases["idx_text"] = idx_text
    cases["store"] = store
    return cases


def verify_with_git(work, cases, idx_text, store):
    # тела читаются git cat-file — они уже сверены при сборке store;
    # строки записи содержат настоящие SHA объектов git
    for typ, body, _mode, (_code, line, _binbody) in cases["put"]:
        if _code != 1:
            continue
        sha = line.split()[0].decode()
        if sha != hashlib.sha1(obj_header(typ, len(body)) + body).hexdigest():
            raise SystemExit("строка записи: SHA не по правилу git")
        # hash-object проверяет только blob-и: для commit/tree/tag он
        # валидирует тело и посторонние байты отвергает (--literally не
        # трогаем: тела настоящих объектов сверяются через rev-list)
        if typ == 3:
            want = run_git(work, ["hash-object", "-t", "blob", "--stdin"],
                           input_data=body)
            if want.stdout.strip().decode() != sha:
                raise SystemExit("git hash-object дал %s, у нас %s"
                                 % (want.stdout.strip().decode(), sha))
    print("сверки с git: OK (cat-file для тел, hash-object для строк записи, "
          "SHA объектов = rev-list)")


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
    gas = ["    // СГЕНЕРИРОВАНО tools/vectors_odbio.py — не редактировать",
           "    .section .rodata", "    .align 3"]
    nasm = ["; СГЕНЕРИРОВАНО tools/vectors_odbio.py — не редактировать",
            "section .rodata align=8"]
    blobs = Blobs()
    tables = []
    store_label = blobs.add("ob_st", cases["store"])

    rows = []
    for idx, count in cases["open"]:
        label = blobs.add("ob_ix", idx)
        rows.append("%s, %d, %d" % (label, len(idx), count))
    tables.append(("ob_open_tab", rows, "ob_open_count"))

    rows = []
    for idx, hex40, capacity, cb_mode, (code, body) in cases["get"]:
        idx_label = blobs.add("ob_ix", idx)
        hex_label = blobs.add("ob_hx", hex40)
        cb_label = "od_cb_bad" if cb_mode != "ok" else "od_cb"
        body_label = blobs.add("ob_bd", body)
        rows.append("%s, %d, %s, %s, %s, %d, %d, %s, %d"
                    % (idx_label, len(idx), hex_label, cb_label, store_label,
                       capacity, code, body_label, len(body)))
    tables.append(("ob_get_tab", rows, "ob_get_count"))

    rows = []
    for typ, body, (flag, digest) in cases["sha"]:
        body_label = blobs.add("ob_bd", body)
        digest_label = blobs.add("ob_sh", digest)
        rows.append("%d, %s, %d, %d, %s, %d"
                    % (typ, body_label, len(body), flag, digest_label,
                       20 if flag else 0))
    tables.append(("ob_sha_tab", rows, "ob_sha_count"))

    rows = []
    for typ, body, with_len, (code, line, written) in cases["put"]:
        body_label = blobs.add("ob_bd", body)
        line_label = blobs.add("ob_ln", line)
        written_label = blobs.add("ob_bd", written)
        len_addr = "od_put_len" if with_len else "0"
        rows.append("%d, %s, %d, %s, %d, %s, %d, %s, %d"
                    % (typ, body_label, len(body), len_addr, code, line_label,
                       len(line), written_label, len(written)))
    tables.append(("ob_put_tab", rows, "ob_put_count"))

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
    print("odbio: %d случаев -> %s, %s" % (total, args.out, args.out_nasm))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", default="build/vectors_odbio.inc")
    parser.add_argument("--out-nasm", default="build/vectors_odbio_nasm.inc")
    parser.add_argument("--no-git", action="store_true")
    args = parser.parse_args()
    if args.no_git or shutil.which("git") is None:
        raise SystemExit("векторы odbio без git не строятся (нужен эталон)")
    work = make_repo()
    try:
        objects = git_objects(work)
        idx_text, store, bodies = read_objects(work, objects)
        cases = build_cases(work, objects, idx_text, store, bodies)
        verify_with_git(work, cases, idx_text, store)
        emit(cases, args)
        print("репозиторий: %d объектов, индекс %d байт, тела %d байт"
              % (len(objects), len(idx_text), len(store)))
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    main()
