#!/usr/bin/env python3
"""Векторы модуля history для aarch64-харнесса: build/vectors_history.inc.

Модель повторяет x86-64 ядро (src/history.asm) буквально: поля заголовка
коммита (родители), время коммитера, разбор строки идентичности с поясом,
календарный текст даты, таблицу «уже видели», очередь по дате и обход
истории в порядке «git rev-list».

Сверки на этапе генерации (независимые источники истины — настоящий git):

1. родители коммитов — с "git rev-list --parents -n1 <sha>";
2. время коммитера — с "git log -1 --format=%ct";
3. секунды и пояс — с "git log -1 --format=%ct|%ci" (смещение читается по
   правилу git: часы*3600 + минуты*60);
4. календарный текст — с "git log -1 --date=default --format=%cd" (вид 0) и
   "--date=short" (вид 1); пояс (вид 2) — из той же строки даты;
5. обход истории — с "git rev-list <tip>" и "git rev-list --no-merges <tip>"
   (наш обход идёт теми же правилами: очередь по времени коммитера, метка
   «видели» при постановке, родители в порядке строк файла коммита).

Границы: 0/1/2 родителей, слияние, коммит без committer, битые строки,
ложные tree/parent в сообщении, секунды на пределе int64, пояс без цифр и с
лишними байтами, таблица «уже видели» полная и с дублями, очередь полная и
пустая, обход одного корня и --no-merges.
"""
import argparse
import hashlib
import pathlib
import shutil
import subprocess
import tempfile


HEX = set(b"0123456789abcdefABCDEF")
INT64_LIMIT = 922337203685477580


def next_sha_model(body, cursor):
    """commit_next_sha: -> (флаг, начало 40 hex, тип, курсор)."""
    end = len(body)
    if cursor >= end:
        return 0, 0, 0, end
    line = cursor
    while line < end:
        eol = line
        while eol < end and body[eol] != 10:
            eol += 1
        if eol == line:
            return 0, 0, 0, end
        space = line
        while space < eol and body[space] != 0x20:
            space += 1
        if space < eol and eol - space - 1 == 40:
            piece = body[space + 1:eol]
            if all(byte in HEX for byte in piece):
                typ = {b"tree": 1, b"parent": 2}.get(body[line:space])
                if typ is not None:
                    return 1, space + 1, typ, eol + 1
        line = eol + 1
    return 0, 0, 0, end


def next_parent_model(body, cursor):
    """commit_next_parent: -> (флаг, смещение 40 hex, курсор)."""
    while True:
        flag, at, typ, cursor = next_sha_model(body, cursor)
        if not flag:
            return 0, 0, len(body)
        if typ == 2:
            return 1, at, cursor


def _digits_model(body, pos, end):
    """Цифры с проверкой переполнения int64 -> (значение, позиция, цифр)."""
    value = 0
    digits = 0
    while pos < end and 0x30 <= body[pos] <= 0x39:
        if value > INT64_LIMIT:
            return None, pos, digits
        if value == INT64_LIMIT and body[pos] - 0x30 > 7:
            return None, pos, digits
        value = value * 10 + body[pos] - 0x30
        digits += 1
        pos += 1
    return value, pos, digits


def committer_time_model(body):
    end = len(body)
    line = 0
    while line < end:
        eol = line
        while eol < end and body[eol] != 10:
            eol += 1
        if eol == line:
            return -1
        if eol - line >= 11 and body[line:line + 10] == b"committer ":
            pos = line + 10
            while pos < eol and body[pos] != 0x3E:
                pos += 1
            if pos >= eol:
                return -1
            pos += 1
            while pos < eol and body[pos] == 0x20:
                pos += 1
            value, pos, digits = _digits_model(body, pos, eol)
            if value is None or not digits:
                return -1
            if pos < eol and body[pos] != 0x20:
                return -1
            return value
        line = eol + 1
    return -1


def ident_time_model(body, kw):
    """-> (флаг, секунды, смещение, был ли пояс)."""
    end = len(body)
    line = 0
    while line < end:
        eol = line
        while eol < end and body[eol] != 10:
            eol += 1
        if eol == line:
            return 0, 0, 0, 0
        if (eol - line > len(kw) and body[line:line + len(kw)] == kw
                and body[line + len(kw)] == 0x20):
            pos = line + len(kw) + 1
            while pos < eol and body[pos] != 0x3E:
                pos += 1
            if pos >= eol:
                return 0, 0, 0, 0
            pos += 1
            while pos < eol and body[pos] == 0x20:
                pos += 1
            seconds, pos, digits = _digits_model(body, pos, eol)
            if seconds is None or not digits:
                return 0, 0, 0, 0
            offset = 0
            has = 0
            if pos < eol:
                while pos < eol and body[pos] == 0x20:
                    pos += 1
                if pos < eol:
                    if body[pos] == 0x2B:
                        negative = False
                        pos += 1
                    elif body[pos] == 0x2D:
                        negative = True
                        pos += 1
                    else:
                        return 0, 0, 0, 0
                    value, pos, digits = _digits_model(body, pos, eol)
                    if value is None or not digits:
                        return 0, 0, 0, 0
                    hours, minutes = divmod(value, 100)
                    offset = hours * 3600 + minutes * 60
                    if negative:
                        offset = -offset
                    has = 1
            return 1, seconds, offset, has
        line = eol + 1
    return 0, 0, 0, 0


WEEKDAYS = [b"Sun", b"Mon", b"Tue", b"Wed", b"Thu", b"Fri", b"Sat"]
MONTHS = [b"Jan", b"Feb", b"Mar", b"Apr", b"May", b"Jun", b"Jul", b"Aug",
          b"Sep", b"Oct", b"Nov", b"Dec"]


def calendar_model(seconds, offset, has_offset, kind, capacity=256):
    if capacity < 64:
        return -1, b""
    hours = int(offset / 3600)
    minutes = int((offset - hours * 3600) / 60)
    total = hours * 100 + minutes
    if not has_offset:
        total = 0
    text_off = (b"-" if total < 0 else b"+") + b"%02d%02d" % (abs(hours),
                                                             abs(minutes))
    if kind == 2:
        return len(text_off), text_off
    local = seconds + (offset if has_offset else 0)
    if local < 0:
        return -2, b""
    days, rest = divmod(local, 86400)
    z = days + 719468
    if z < 0:
        return -2, b""
    era, doe = divmod(z, 146097)
    yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
    year = yoe + era * 400
    doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
    mp = (5 * doy + 2) // 153
    day = doy - (153 * mp + 2) // 5 + 1
    month = mp + 3 if mp < 10 else mp - 9
    if month <= 2:
        year += 1
    weekday = (days + 4) % 7
    if kind == 1:
        text = b"%04d-%02d-%02d" % (year, month, day)
    else:
        hours, rest = divmod(rest, 3600)
        minutes, secs = divmod(rest, 60)
        text = (WEEKDAYS[weekday] + b" " + MONTHS[month - 1] + b" "
                + str(day).encode() + b" "
                + b"%02d:%02d:%02d" % (hours, minutes, secs) + b" "
                + str(year).encode() + b" " + text_off)
    return len(text), text


def seen_model(keys, bits=8):
    size = 1 << bits
    slots = [None] * size
    codes = []
    for key in keys:
        index = int.from_bytes(key[:8], "big") & (size - 1)
        used = 0
        while True:
            slot = slots[index]
            if slot is None:
                slots[index] = key
                codes.append(0)
                break
            if slot == key:
                codes.append(1)
                break
            index = (index + 1) & (size - 1)
            used += 1
            if used >= size:
                codes.append(-1)
                break
    return codes


def pq_model(pushes, capacity=64):
    queue = []
    codes = []
    for time, sha in pushes:
        if len(queue) >= capacity:
            codes.append(0)
            continue
        pos = 0
        while pos < len(queue) and queue[pos][0] >= time:
            pos += 1
        queue.insert(pos, (time, sha))
        codes.append(1)
    return codes, queue


def walk_model(commits, tips):
    index = {sha: pos for pos, (sha, time, parents) in enumerate(commits)}
    seen = set()
    queue = []
    order = []

    def push(sha):
        if sha in seen or sha not in index:
            return
        seen.add(sha)
        entry = (commits[index[sha]][1], sha)
        pos = 0
        while pos < len(queue) and queue[pos][0] >= entry[0]:
            pos += 1
        queue.insert(pos, entry)

    for tip in tips:
        push(tip)
    while queue:
        time, sha = queue.pop(0)
        order.append(sha)
        for parent in commits[index[sha]][2]:
            push(parent)
    return order


def git_env(work):
    return {
        "GIT_CONFIG_NOSYSTEM": "1", "HOME": work,
        "GIT_AUTHOR_NAME": "A U Thor", "GIT_AUTHOR_EMAIL": "a@example.com",
        "GIT_COMMITTER_NAME": "C O Mitter", "GIT_COMMITTER_EMAIL": "c@example.com",
    }


def run_git(work, args, env=None, check=True):
    full_env = {"PATH": "/usr/bin:/bin:/usr/local/bin"}
    full_env.update(git_env(work))
    if env:
        full_env.update(env)
    return subprocess.run(["git", "-C", work] + args, check=check,
                          capture_output=True, timeout=180, env=full_env)


def git_text(work, args, env=None):
    return run_git(work, args, env=env).stdout.decode()


def make_repo():
    work = tempfile.mkdtemp(prefix="vechist-")
    run_git(work, ["init", "-q", "-b", "master"])
    path = pathlib.Path(work)
    stamps = [1700000000, 1700000100, 1700003200, 1700000300, 1700000400,
              1700006000, 1699990000]

    def commit(files, message, stamp, zone="+0300"):
        for name, body in files.items():
            target = path / name
            target.parent.mkdir(parents=True, exist_ok=True)
            target.write_bytes(body)
        run_git(work, ["add", "-A"])
        env = {"GIT_AUTHOR_DATE": "%d %s" % (stamp, zone),
               "GIT_COMMITTER_DATE": "%d %s" % (stamp, zone)}
        run_git(work, ["commit", "-q", "-m", message], env=env)
        return git_text(work, ["rev-parse", "HEAD"]).strip()

    commit({"a.txt": b"alpha\n"}, "first", stamps[0])
    commit({"a.txt": b"alpha\nb\n"}, "second", stamps[1])
    run_git(work, ["checkout", "-q", "-b", "side", "HEAD~1"])
    commit({"side.txt": b"side\n"}, "side", stamps[2], "-0530")
    run_git(work, ["checkout", "-q", "master"])
    run_git(work, ["merge", "-q", "--no-ff", "-m", "merge side", "side"],
            env={"GIT_AUTHOR_DATE": "%d +0300" % stamps[3],
                 "GIT_COMMITTER_DATE": "%d +0300" % stamps[3]})
    commit({"c.txt": b"c\n"}, "after", stamps[4])
    run_git(work, ["tag", "-a", "-m", "release", "v1.0"], env={
        "GIT_COMMITTER_DATE": "%d +0300" % stamps[5]})
    run_git(work, ["checkout", "-q", "-b", "old", "HEAD~3"])
    commit({"old.txt": b"old\n"}, "old", stamps[6])
    run_git(work, ["checkout", "-q", "master"])
    return work


def commit_body(work, sha):
    return run_git(work, ["cat-file", "commit", sha]).stdout


def commit_list(work):
    text = git_text(work, ["rev-list", "--all"])
    out = []
    for sha in text.split():
        parents = git_text(work, ["rev-list", "--parents", "-n1",
                                  sha]).split()[1:]
        stamp = int(git_text(work, ["log", "-1", "--format=%ct", sha]).strip())
        out.append((sha.encode(), stamp, [item.encode() for item in parents]))
    return out


def build_cases(work):
    cases = {}
    commits = commit_list(work)
    by_sha = {sha: (stamp, parents) for sha, stamp, parents in commits}
    cnp = []
    for sha, stamp, parents in commits:
        body = commit_body(work, sha)
        if next_parent_model(body, 0)[0] != (1 if parents else 0):
            raise SystemExit("родители %s не совпали с rev-list" % sha.decode())
        for cursor in (0, len(body), len(body) // 2):
            cnp.append((body, cursor, next_parent_model(body, cursor)))
    fake = (b"tree " + b"0" * 40 + b"\nparent " + b"1" * 40
            + b"\n\nauthor A <a> 1 +0000\ncommitter A <a> 2 +0000\n\n"
            + b"parent " + b"2" * 40 + b"\n")
    for body in (fake, b"tree " + b"2" * 40 + b"\n\nmsg\n",
                 b"parent " + b"3" * 40 + b"\n",
                 b"parent " + b"4" * 40 + b"\ntree " + b"5" * 40 + b"\n",
                 b"parent 0123\n", b"", b"parent \n",
                 b"parent " + b"6" * 40 + b"\nparent " + b"7" * 40 + b"\n"):
        cnp.append((body, 0, next_parent_model(body, 0)))
        cnp.append((body, 3, next_parent_model(body, 3)))
    cases["cnp"] = cnp

    cct = []
    for sha, stamp, parents in commits:
        body = commit_body(work, sha)
        want = int(git_text(work, ["log", "-1", "--format=%ct", sha]).strip())
        got = committer_time_model(body)
        if got != want:
            raise SystemExit("время коммитера %s: %d != %d"
                             % (sha.decode(), got, want))
        cct.append((body, got))
    for body in (b"committer A <a> 1700000000 +0300\n",
                 b"committer A <a> 1700000000\n",
                 b"committer A <a>1700000000 +0300\n",
                 b"committer A <a> 17x +0300\n",
                 b"committer A <a>\n",
                 b"committer 1700000000 +0300\n",
                 b"author A <a> 1700000000 +0300\n",
                 b"committer A <a> 99999999999999999999 +0300\n",
                 b"committer A <a> 9223372036854775807 +0300\n",
                 b"committer A <a> 9223372036854775808 +0300\n",
                 b"committer A <a> 1700000000 +0300\n\ncommitter A <a> 1 +0000\n",
                 b"\ncommitter A <a> 1 +0000\n"):
        cct.append((body, committer_time_model(body)))
    cases["cct"] = cct

    it = []
    for sha, stamp, parents in commits:
        body = commit_body(work, sha)
        text = git_text(work, ["log", "-1", "--format=%ct|%ci", sha]).strip()
        want = int(text.split("|")[0])
        zone = text.split("|")[1].split()[-1]
        minutes = int(zone[1:3]) * 60 + int(zone[3:5])
        want_off = minutes * 60 * (-1 if zone[0] == "-" else 1)
        got = ident_time_model(body, b"committer")
        if not got[0] or got[1] != want or got[2] != want_off:
            raise SystemExit("ident_time %s: %s != %d/%d"
                             % (sha.decode(), got, want, want_off))
        it.append((body, b"committer", got))
        it.append((body, b"author", ident_time_model(body, b"author")))
    tags = git_text(work, ["for-each-ref", "--format=%(objectname)",
                           "refs/tags"]).split()
    for sha in tags:
        body = run_git(work, ["cat-file", "tag", sha.strip()]).stdout
        it.append((body, b"tagger", ident_time_model(body, b"tagger")))
        it.append((body, b"committer", ident_time_model(body, b"committer")))
    for body in (b"committer A <a> 1700000000 +0300\n",
                 b"committer A <a> 1700000000 -0530\n",
                 b"committer A <a> 1700000000 +054500\n",
                 b"committer A <a> 1700000000 +05\n",
                 b"committer A <a> 1700000000 +9999\n",
                 b"committer A <a> 1700000000\n",
                 b"committer A <a> 1700000000 +0300x\n",
                 b"committer A <a> 1700000000 +\n",
                 b"committer A <a> x +0300\n",
                 b"committer A <a> 9223372036854775808 +0300\n"):
        it.append((body, b"committer", ident_time_model(body, b"committer")))
    cases["it"] = it

    ic = []
    for sha, stamp, parents in commits:
        text = git_text(work, ["log", "-1", "--date=default", "--format=%cd",
                               sha]).strip()
        short = git_text(work, ["log", "-1", "--date=short", "--format=%cd",
                                sha]).strip()
        zone = text.split()[-1]
        minutes = int(zone[1:3]) * 60 + int(zone[3:5])
        off = minutes * 60 * (-1 if zone[0] == "-" else 1)
        for kind, want in ((0, text), (1, short)):
            code, got = calendar_model(stamp, off, 1, kind)
            if got.decode() != want:
                raise SystemExit("календарь %s вид %d: %r != %r"
                                 % (sha.decode(), kind, got.decode(), want))
            ic.append((stamp, off, 1, kind, code, got))
        ic.append((stamp, off, 1, 2, *calendar_model(stamp, off, 1, 2)))
    for seconds, off, has, kind in ((0, 0, 0, 0), (0, 0, 0, 1), (1, 0, 0, 0),
                                    (86399, 0, 0, 0), (86400, 0, 0, 0),
                                    (1700000000, 0, 0, 2),
                                    (1700000000, 10800, 1, 0),
                                    (1700000000, -19800, 1, 0),
                                    (951782400, 0, 0, 0),
                                    (-1, 0, 0, 0), (-1, 3600, 1, 0),
                                    (1700000000, 0, 0, 1),
                                    (253402300799, 0, 0, 0)):
        ic.append((seconds, off, has, kind, *calendar_model(seconds, off, has,
                                                            kind)))
    cases["ic"] = ic

    shas = [bytes.fromhex(sha.decode()) for sha, stamp, parents in commits]
    seen = [[], [shas[0]], [shas[0], shas[0]], shas, list(reversed(shas))]
    many = [hashlib.sha1(b"x%d" % index).digest() for index in range(300)]
    seen.append(many)
    cases["seen"] = [[(key, code) for key, code in zip(keys, seen_model(keys))]
                     for keys in seen]

    order = sorted(commits, key=lambda item: item[1], reverse=True)
    pushes = [(stamp, bytes.fromhex(sha.decode()))
              for sha, stamp, parents in commits]
    codes, popped = pq_model(pushes)
    want_order = [bytes.fromhex(sha.decode())
                  for sha, stamp, parents in order]
    if [sha for time, sha in popped] != want_order:
        raise SystemExit("очередь: порядок разошёлся с сортировкой по времени")
    pq = [(pushes, codes, popped)]
    equal = [(1000, hashlib.sha1(b"a").digest()),
             (1000, hashlib.sha1(b"b").digest()),
             (2000, hashlib.sha1(b"c").digest()),
             (1000, hashlib.sha1(b"d").digest())]
    codes_e, popped_e = pq_model(equal)
    pq.append((equal, codes_e, popped_e))
    pq.append(([], [], []))
    cases["pq"] = pq

    walk = []
    tips = [commits[-1][0]] if commits else []
    roots = [sha for sha, stamp, parents in commits if not parents]
    for name, tip_list in (("all", tips), ("roots", roots),
                           ("merge", [sha for sha, stamp, parents in commits
                                      if len(parents) == 2][:1])):
        order = walk_model(commits, tip_list)
        want = git_text(work, ["rev-list"] + [tip.decode()
                                              for tip in tip_list]).split()
        if [sha.decode() for sha in order] != want:
            raise SystemExit("обход %s разошёлся с rev-list" % name)
        walk.append((tip_list, order, False))
        if name == "all":
            order_nm = [sha for sha in order if len(by_sha[sha][1]) <= 1]
            want_nm = git_text(work, ["rev-list", "--no-merges",
                                      tips[0].decode()]).split()
            if [sha.decode() for sha in order_nm] != want_nm:
                raise SystemExit("обход --no-merges разошёлся с rev-list")
            walk.append((tip_list, order_nm, True))
    cases["walk"] = walk
    cases["commits"] = commits
    return cases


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


def records(records_list, width):
    out = bytearray()
    for record in records_list:
        out += record
    return bytes(out)


def pq_record(time, sha):
    return int(time).to_bytes(8, "little", signed=True) + sha


def walk_commit(index_of, sha, time, parents):
    sha = bytes.fromhex(sha.decode()) if isinstance(sha, bytes) else sha
    body = (sha[:8] + sha[8:16] + sha[16:20].ljust(8, b"\0")
            + int(time).to_bytes(8, "little", signed=True)
            + len(parents).to_bytes(8, "little"))
    p0 = index_of[parents[0]].to_bytes(8, "little") if parents else b"\0" * 8
    p1 = (index_of[parents[1]].to_bytes(8, "little")
          if len(parents) > 1 else b"\0" * 8)
    return body + p0 + p1


def emit(cases, args):
    gas = ["    // СГЕНЕРИРОВАНО tools/vectors_history.py — не редактировать",
           "    .section .rodata", "    .align 3"]
    nasm = ["; СГЕНЕРИРОВАНО tools/vectors_history.py — не редактировать",
            "section .rodata align=8"]
    blobs = Blobs()
    tables = []

    rows = []
    for body, cursor, (flag, at, next_cursor) in cases["cnp"]:
        label = blobs.add("hi_tb", body)
        if flag:
            rows.append("%s, %d, %d, 1, %d, %d"
                        % (label, len(body), cursor, at, next_cursor))
        else:
            rows.append("%s, %d, %d, 0, 0, %d"
                        % (label, len(body), cursor, len(body)))
    tables.append(("hi_cnp_tab", rows, "hi_cnp_count"))

    rows = []
    for body, want in cases["cct"]:
        label = blobs.add("hi_tb", body)
        rows.append("%s, %d, %d" % (label, len(body), want))
    tables.append(("hi_cct_tab", rows, "hi_cct_count"))

    rows = []
    for body, kw, (flag, seconds, offset, has) in cases["it"]:
        label = blobs.add("hi_tb", body)
        kw_label = blobs.add("hi_kw", kw)
        rows.append("%s, %d, %s, %d, %d, %d, %d, %d"
                    % (label, len(body), kw_label, len(kw), flag, seconds,
                       offset, has))
    tables.append(("hi_it_tab", rows, "hi_it_count"))

    rows = []
    for seconds, offset, has, kind, code, text in cases["ic"]:
        text_label = blobs.add("hi_ic", text)
        rows.append("%d, %d, %d, %d, %d, %s, %d"
                    % (seconds, offset, has, kind, code, text_label, len(text)))
    tables.append(("hi_ic_tab", rows, "hi_ic_count"))

    rows = []
    for pairs in cases["seen"]:
        keys = b"".join(key for key, code in pairs)
        codes = b"".join(int(code).to_bytes(8, "little", signed=True)
                         for key, code in pairs)
        rows.append("%d, %s, %s" % (len(pairs), blobs.add("hi_sk", keys),
                                    blobs.add("hi_sc", codes)))
    tables.append(("hi_seen_tab", rows, "hi_seen_count"))

    rows = []
    for pushes, codes, popped in cases["pq"]:
        push_bytes = b"".join(pq_record(time, sha) for time, sha in pushes)
        code_bytes = b"".join(int(code).to_bytes(8, "little", signed=True)
                              for code in codes)
        pop_bytes = b"".join(pq_record(time, sha) for time, sha in popped)
        rows.append("%d, %s, %d, %s, %d, %s, %s"
                    % (len(pushes), blobs.add("hi_pp", push_bytes),
                       len(popped), blobs.add("hi_po", pop_bytes),
                       len(codes), blobs.add("hi_pc", code_bytes), "0"))
    tables.append(("hi_pq_tab", rows, "hi_pq_count"))

    walk_rows = []
    for tip_list, order, nomerge in cases["walk"]:
        commits = cases["commits"]
        index_of = {sha: pos for pos, (sha, time, parents)
                    in enumerate(commits)}
        table = b"".join(walk_commit(index_of, sha, time, parents)
                         for sha, time, parents in commits)
        tips = b"".join(index_of[tip].to_bytes(8, "little") for tip in tip_list)
        expected = b"".join(index_of[sha].to_bytes(8, "little") for sha in order)
        walk_rows.append("%d, %s, %d, %s, %d, %s, %d"
                         % (len(commits), blobs.add("hi_wc", table),
                            len(tip_list), blobs.add("hi_wt", tips),
                            len(order), blobs.add("hi_we", expected),
                            1 if nomerge else 0))
    # пустая история: ни коммитов, ни ожиданий
    walk_rows.append("0, %s, 0, %s, 0, %s, 0"
                     % (blobs.add("hi_wc", b""), blobs.add("hi_wt", b""),
                        blobs.add("hi_we", b"")))
    tables.append(("hi_walk_tab", walk_rows, "hi_walk_count"))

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
    print("history: %d случаев -> %s, %s" % (total, args.out, args.out_nasm))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", default="build/vectors_history.inc")
    parser.add_argument("--out-nasm", default="build/vectors_history_nasm.inc")
    parser.add_argument("--no-git", action="store_true")
    args = parser.parse_args()
    if args.no_git or shutil.which("git") is None:
        raise SystemExit("векторы history без git не строятся (нужен эталон)")
    work = make_repo()
    try:
        cases = build_cases(work)
        emit(cases, args)
        print("репозиторий: %d коммитов, обходов %d"
              % (len(cases["commits"]), len(cases["walk"])))
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    main()
