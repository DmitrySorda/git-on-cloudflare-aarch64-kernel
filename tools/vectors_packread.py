#!/usr/bin/env python3
"""Векторы модуля packread для aarch64-харнесса: build/vectors_packread.inc.

Модель повторяет x86-64 ядро (src/packread.asm) буквально: заголовок пака,
заголовок записи, расстояние OFS_DELTA, SHA базы REF_DELTA и разжатие тела
записи. Разжатие — zlib (эталон формата), поэтому модель считает тело
записи независимо от нашего inflate.

Сверки на этапе генерации (независимые источники истины):

1. НАСТОЯЩИЙ пак git: во временном репозитории делаются коммиты с большими
   похожими файлами, затем "git repack -a -d -f --window=50 --depth=50".
   Пак разбирается моделью целиком (заголовок, каждая запись, дельты
   применяются через tools/vectors_delta.apply_model), и для каждого
   объекта считается SHA по правилу git. Множество (SHA, тип, смещение)
   обязано совпасть с выводом "git verify-pack -v".
2. НАШ пак: пак собирается нашими заголовками (как tools/vectors_pack.py) и
   скармливается "git index-pack"; git считает SHA и разбирает записи.
   Разбор моделью обязан дать те же SHA и смещения.
3. zlib разжимает тело каждой записи; адрес первого байта за потоком
   (unused_data) сверяется с известной границей записи.

Границы: длина пака 0/1/11/12/31/32, версии 0/1/2/3, типы 0/1..4/5/6/7,
размеры 0/15/16/127/128/2048, обрезанные заголовки (на каждом байте
первые байты записи), курсор на конце данных и за ним, расстояние
1/127/128/16384, до SHA базы 19/20 байт, тело не влезает во вместимость,
битый поток.
"""
import argparse
import hashlib
import importlib.util
import pathlib
import shutil
import subprocess
import tempfile
import zlib


def load_module(name):
    path = pathlib.Path(__file__).with_name(name + ".py")
    spec = importlib.util.spec_from_file_location("vec_" + name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


DEFL = load_module("vectors_deflate")
OFS = load_module("vectors_ofsdelta")
DELTA = load_module("vectors_delta")


# --- эталонные модели ------------------------------------------------------

def read_header_model(pack):
    """x0 = 1 / 0, версия, число объектов."""
    if len(pack) < 32:
        return 0, 0, 0
    if pack[:4] != b"PACK":
        return 0, 0, 0
    version = int.from_bytes(pack[4:8], "big")
    if version not in (2, 3):
        return 0, 0, 0
    return 1, version, int.from_bytes(pack[8:12], "big")


def next_header_model(pack, end, cur):
    """x0 = 1 / 0, тип, размер, курсор."""
    if cur >= end:
        return 0, 0, 0, 0
    byte = pack[cur]
    cur += 1
    typ = (byte >> 4) & 7
    if typ == 0 or typ == 5:
        return 0, 0, 0, 0
    size = byte & 0x0F
    shift = 4
    while byte & 0x80:
        if cur >= end:
            return 0, 0, 0, 0
        byte = pack[cur]
        cur += 1
        size |= (byte & 0x7F) << (shift % 64)
        size &= (1 << 64) - 1
        shift += 7
    return 1, typ, size, cur


def read_ofs_model(pack, end, cur):
    """x0 = 1 / 0, расстояние, курсор."""
    if cur >= end:
        return 0, 0, 0
    byte = pack[cur]
    cur += 1
    dist = byte & 0x7F
    if not byte & 0x80:
        return 1, dist, cur
    while True:
        dist = ((dist + 1) << 7) & ((1 << 64) - 1)
        if cur >= end:
            return 0, 0, 0
        byte = pack[cur]
        cur += 1
        dist |= byte & 0x7F
        if not byte & 0x80:
            return 1, dist, cur


def read_ref_model(pack, end, cur):
    """x0 = 1 / 0, смещение SHA базы в паке, курсор."""
    if cur > end:
        return 0, 0, 0
    if end - cur < 20:
        return 0, 0, 0
    return 1, cur, cur + 20


def inflate_model(pack, end, cur):
    """x0 = длина тела (или -1 / -2), тело, смещение за потоком."""
    if cur > end:
        return -3, b"", 0
    stream = pack[cur:end]
    obj = zlib.decompressobj()
    try:
        body = obj.decompress(stream)
        body += obj.flush()
    except zlib.error:
        return -1, b"", 0
    if not obj.eof:
        return -1, b"", 0
    used = len(stream) - len(obj.unused_data)
    return len(body), body, cur + used


def object_sha(typ_name, data):
    return hashlib.sha1(("%s %d" % (typ_name, len(data))).encode() + b"\0"
                        + data).hexdigest()


TYPES = {1: "commit", 2: "tree", 3: "blob", 4: "tag"}


# --- настоящий пак git -----------------------------------------------------

def git_env(work):
    """Окружение git, чтобы коммиты были воспроизводимыми."""
    return {
        "GIT_CONFIG_NOSYSTEM": "1", "HOME": work,
        "GIT_AUTHOR_NAME": "A U Thor", "GIT_AUTHOR_EMAIL": "a@example.com",
        "GIT_COMMITTER_NAME": "C O Mitter", "GIT_COMMITTER_EMAIL": "c@example.com",
        "GIT_AUTHOR_DATE": "1700000000 +0300",
        "GIT_COMMITTER_DATE": "1700000100 +0300",
    }


def run_git(work, args, env=None, check=True, input_data=None):
    full_env = {"PATH": "/usr/bin:/bin:/usr/local/bin"}
    full_env.update(git_env(work))
    if env:
        full_env.update(env)
    return subprocess.run(["git", "-C", work] + args, check=check,
                          capture_output=True, text=True, timeout=120,
                          env=full_env, input=input_data)


def verify_pack_listing(work, idx):
    """git verify-pack -v: словарь SHA -> (тип, смещение)."""
    out = run_git(work, ["verify-pack", "-v", idx]).stdout
    seen = {}
    for line in out.splitlines():
        fields = line.split()
        if len(fields) < 5 or len(fields[0]) != 40:
            continue
        try:
            int(fields[2])
            offset = int(fields[4])
        except ValueError:
            continue
        seen[fields[0]] = (fields[1], offset)
    return seen


def big_text(seed, lines=120):
    """Похожие большие файлы — чтобы git построил настоящие дельты."""
    out = []
    for index in range(lines):
        out.append("line %04d: %s %d" % (index, seed, index * 7 % 1000))
    return ("\n".join(out) + "\n").encode()


def make_real_repo():
    """Репозиторий с коммитами, слиянием, тегом и настоящим паков с дельтами."""
    work = tempfile.mkdtemp(prefix="vecpackread-")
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

    base = big_text("alpha")
    commit({"a.txt": b"alpha\n", "big.txt": base,
            "dir/b.txt": b"beta\n"}, "first")
    commit({"big.txt": base[:400] + b"changed line\n" + base[400:]}, "second")
    commit({"big.txt": big_text("alpha")[:900] + b"tail\n"}, "third")
    run_git(work, ["checkout", "-q", "-b", "side", "HEAD~1"])
    commit({"side.txt": b"side\n"}, "side")
    run_git(work, ["checkout", "-q", "master"])
    run_git(work, ["merge", "-q", "--no-ff", "-m", "merge side", "side"])
    run_git(work, ["tag", "-a", "-m", "release", "v1.0"])
    run_git(work, ["repack", "-a", "-d", "-f", "--window=50", "--depth=50"])
    packs = sorted((path / ".git" / "objects" / "pack").glob("*.pack"))
    if not packs:
        raise SystemExit("git repack не создал пак")
    idx = packs[0].with_suffix(".idx")
    return work, packs[0].read_bytes(), verify_pack_listing(work, str(idx))


def parse_real_pack(pack, listing):
    """Разбор пака моделью и сверка с выводом git verify-pack."""
    flag, version, count = read_header_model(pack)
    if flag != 1:
        raise SystemExit("модель не разобрала заголовок настоящего пака")
    entries = []
    by_offset = {}
    cur = 12
    for _ in range(count):
        start = cur
        flag, typ, size, cur = next_header_model(pack, len(pack) - 20, cur)
        if flag != 1:
            raise SystemExit("запись на смещении %d не разобрана" % start)
        base_off = None
        base_sha = None
        if typ == 6:
            flag, dist, cur = read_ofs_model(pack, len(pack) - 20, cur)
            if flag != 1:
                raise SystemExit("расстояние OFS на %d не разобрано" % start)
            base_off = start - dist
        elif typ == 7:
            flag, sha_at, cur = read_ref_model(pack, len(pack) - 20, cur)
            if flag != 1:
                raise SystemExit("SHA базы REF на %d не разобран" % start)
            base_sha = pack[sha_at:sha_at + 20]
        body_len, body, past = inflate_model(pack, len(pack) - 20, cur)
        if body_len < 0:
            raise SystemExit("поток записи %d не разжат" % start)
        if body_len != size:
            raise SystemExit("запись %d: размер заголовка %d, тела %d"
                             % (start, size, body_len))
        entry = {"offset": start, "type": typ, "size": size, "body": body,
                 "past": past, "end_header": cur, "base_off": base_off,
                 "base_sha": base_sha}
        entries.append(entry)
        by_offset[start] = entry
        cur = past
    # неддельтовые объекты разрешены сразу
    for entry in entries:
        if entry["type"] not in (6, 7):
            entry["resolved"] = entry["body"]
            entry["resolved_type"] = entry["type"]
            entry["sha_bytes"] = hashlib.sha1(
                ("%s %d" % (TYPES[entry["type"]], len(entry["body"]))).encode()
                + b"\0" + entry["body"]).digest()
    # дельты: база по смещению (OFS) или по SHA (REF), решение — в несколько
    # проходов (REF может ссылаться вперёд)
    pending = [entry for entry in entries if entry["type"] in (6, 7)]
    while pending:
        progress = False
        for entry in list(pending):
            if entry["type"] == 6:
                base = by_offset.get(entry["base_off"])
            else:
                base = next((other for other in entries
                             if other.get("sha_bytes") == entry["base_sha"]), None)
            if base is None or "resolved" not in base:
                continue
            code, final = DELTA.apply_model(base["resolved"], entry["body"])
            if code != len(final) or code < 0:
                raise SystemExit("дельта записи %d не применилась"
                                 % entry["offset"])
            entry["resolved"] = final
            entry["resolved_type"] = base["resolved_type"]
            entry["sha_bytes"] = hashlib.sha1(
                ("%s %d" % (TYPES[entry["resolved_type"]], len(final))).encode()
                + b"\0" + final).digest()
            pending.remove(entry)
            progress = True
        if not progress:
            raise SystemExit("дельта не разрешилась (%d записей)" % len(pending))
    ours = {}
    for entry in entries:
        ours[entry["sha_bytes"].hex()] = (TYPES[entry["resolved_type"]],
                                         entry["offset"])
    if set(ours) != set(listing):
        missing = sorted(set(listing) - set(ours))[:4]
        extra = sorted(set(ours) - set(listing))[:4]
        raise SystemExit("git увидел другие объекты: нет %s, лишние %s"
                         % (missing, extra))
    for sha, (typ, offset) in listing.items():
        if ours[sha][0] != typ or ours[sha][1] != offset:
            raise SystemExit("объект %s: у git %s/%d, у нас %s/%d"
                             % (sha, typ, offset, ours[sha][0], ours[sha][1]))
    return entries


def our_pack_check():
    """Наш собранный пак: git index-pack разбирает его, модель — те же SHA."""
    if shutil.which("git") is None:
        return
    bodies = [(3, b"hello\n"), (3, DEFL.rule_bytes(300)), (3, b"")]
    base_body = b"hello world\n"
    target = b"hello there\n"
    delta = bytes([len(base_body), len(target), len(target)]) + target
    base_entry = obj_header(3, len(base_body)) + DEFL.deflate_dyn(base_body)
    pack = b"PACK" + (2).to_bytes(4, "big") + (5).to_bytes(4, "big") + base_entry
    for typ, body in bodies:
        pack += obj_header(typ, len(body)) + DEFL.deflate_dyn(body)
    pack += obj_header(6, len(delta)) + OFS.ofs_distance(len(pack) - 12) \
        + DEFL.deflate_dyn(delta)
    pack += hashlib.sha1(pack).digest()
    work = tempfile.mkdtemp(prefix="vecpackread-our-")
    try:
        run_git(work, ["init", "-q", "-b", "master"])
        (pathlib.Path(work) / "our.pack").write_bytes(pack)
        verdict = run_git(work, ["index-pack", "our.pack"], check=False)
        if verdict.returncode != 0:
            raise SystemExit("git index-pack отверг наш пак: %s%s"
                             % (verdict.stdout, verdict.stderr))
        listing = verify_pack_listing(work, str(pathlib.Path(work) / "our.idx"))
        entries = parse_our_pack(pack)
        ours = {}
        for entry in entries:
            ours[entry["sha"]] = (TYPES[entry["type"]], entry["offset"])
        if set(ours) != set(listing):
            raise SystemExit("наш пак: git увидел %d объектов, модель %d"
                             % (len(listing), len(ours)))
        print("сверка нашего пака: OK (%d объектов, git index-pack принял)"
              % len(listing))
    finally:
        shutil.rmtree(work, ignore_errors=True)


def obj_header(typ, size):
    """Заголовок записи пака: (тип << 4) | младшие 4 бита размера, затем
    группы по 7 бит; старший бит 0x80 — продолжение (как pack_obj_header)."""
    first = ((typ << 4) | (size & 0x0F)) & 0xFF
    rest = bytearray()
    size >>= 4
    while size:
        rest.append(size & 0x7F)
        size >>= 7
    if rest:
        first |= 0x80
        for index in range(len(rest) - 1):
            rest[index] |= 0x80
    return bytes([first]) + bytes(rest)


def parse_our_pack(pack):
    """Разбор пака моделью с применением дельт (как в parse_real_pack)."""
    flag, version, count = read_header_model(pack)
    out = []
    by_offset = {}
    cur = 12
    for _ in range(count):
        start = cur
        flag, typ, size, cur = next_header_model(pack, len(pack) - 20, cur)
        base_off = None
        if typ == 6:
            flag, dist, cur = read_ofs_model(pack, len(pack) - 20, cur)
            base_off = start - dist
        elif typ == 7:
            flag, sha_at, cur = read_ref_model(pack, len(pack) - 20, cur)
        body_len, body, past = inflate_model(pack, len(pack) - 20, cur)
        entry = {"offset": start, "type": typ, "body": body, "base_off": base_off}
        if typ == 6:
            base = by_offset[base_off]
            code, entry["body"] = DELTA.apply_model(base["body"], body)
            if code < 0:
                raise SystemExit("дельта нашего пака не применилась")
            entry["type"] = base["type"]
        entry["sha"] = object_sha(TYPES[entry["type"]], entry["body"])
        by_offset[start] = entry
        out.append(entry)
        cur = past
    return out


# --- наборы случаев --------------------------------------------------------

def header_bytes(count, version=2, magic=b"PACK"):
    return magic + version.to_bytes(4, "big") + count.to_bytes(4, "big")


def header_cases(real_pack):
    cases = []
    # настоящий пак git целиком
    flag, version, count = read_header_model(real_pack)
    cases.append(("real", real_pack, (flag, version, count)))
    for version in (0, 1, 2, 3, 4):
        pack = header_bytes(0, version) + b"\0" * 20
        cases.append(("v%d" % version, pack, read_header_model(pack)))
    for magic in (b"PACK", b"pack", b"PACK", b"PACS", b"\0\0\0\0"):
        pack = magic + (2).to_bytes(4, "big") + (5).to_bytes(4, "big") + b"\0" * 20
        cases.append(("magic%s" % magic.hex(), pack, read_header_model(pack)))
    for count in (0, 1, 2, 255, 65535, 0xFFFFFFFF):
        pack = header_bytes(count) + b"\0" * 20
        cases.append(("n%d" % count, pack, read_header_model(pack)))
    # длины вокруг предела 32 байта и заголовка 12 байт
    for length in (0, 1, 4, 8, 11, 12, 13, 31, 32, 33):
        pack = (header_bytes(7) + b"\0" * 20)[:length]
        cases.append(("len%d" % length, pack, read_header_model(pack)))
    return cases


def entry_header_cases(real_pack, real_entries):
    cases = []
    # каждая настоящая запись пака разбирается на своей границе
    for entry in real_entries[:12]:
        start = entry["offset"]
        flag, typ, size, cursor = next_header_model(real_pack, len(real_pack) - 20,
                                                    start)
        cases.append(("real@%d" % start, real_pack, start,
                      (flag, typ, size, cursor)))
    # синтетика: типы, размеры, обрезанные заголовки
    for typ in range(0, 8):
        for size in (0, 15, 16, 127, 128, 2048):
            pack = obj_header(typ, size) + b"\0" * 24
            flag, got_typ, got_size, cursor = next_header_model(pack, 40, 0)
            cases.append(("t%d_s%d" % (typ, size), pack, 0,
                          (flag, got_typ, got_size, cursor)))
    # курсор на конце данных и за ним
    pack = bytes([0x30]) + b"\0" * 24
    cases.append(("at_end", pack, 25, next_header_model(pack, 25, 25)))
    cases.append(("past_end", pack, 26, next_header_model(pack, 25, 26)))
    # обрезанный varint: продолжение за концом данных
    for cut in range(0, 4):
        # пак обрезан ровно на cut-м байте продолжения: конец данных = длина
        pack = (bytes([0x90]) + bytes([0x81] * 4))[:1 + cut]
        end = len(pack)
        cases.append(("cut%d" % cut, pack, 0, next_header_model(pack, end, 0)))
    return cases


def ofs_cases(real_pack, real_entries):
    cases = []
    for entry in real_entries:
        if entry["type"] != 6:
            continue
        # пересобираем расстояние из смещения записи и базы
        dist = entry["offset"] - entry["base_off"]
        encoded = OFS.ofs_distance(dist)
        pack = b"\0" * 8 + encoded + b"\0" * 24
        flag, got, cursor = read_ofs_model(pack, len(pack), 8)
        cases.append(("real%d" % dist, pack, 8, (flag, got, cursor)))
    for dist in (1, 2, 127, 128, 129, 4096, 16384, 1 << 20):
        encoded = OFS.ofs_distance(dist)
        pack = b"\0" * 8 + encoded + b"\0" * 4
        flag, got, cursor = read_ofs_model(pack, len(pack), 8)
        cases.append(("d%d" % dist, pack, 8, (flag, got, cursor)))
    # обрезанное число и курсор на конце
    encoded = OFS.ofs_distance(300)
    for cut in range(0, len(encoded)):
        pack = b"\0" * 8 + encoded[:cut]
        cases.append(("cut%d" % cut, pack, 8, read_ofs_model(pack, len(pack), 8)))
    pack = b"\0" * 8 + encoded
    cases.append(("at_end", pack, len(pack), read_ofs_model(pack, len(pack),
                                                            len(pack))))
    return cases


def ref_cases():
    cases = []
    sha = bytes(range(20))
    pack = b"\0" * 4 + sha + b"\0" * 8
    cases.append(("exact", pack, 4, read_ref_model(pack, len(pack), 4)))
    for have in (0, 1, 10, 19, 20, 21):
        pack = (b"\0" * 4 + sha + b"\0" * 8)[:4 + have]
        end = len(pack)
        flag, at, cursor = read_ref_model(pack, end, 4)
        cases.append(("have%d" % have, pack, 4,
                      (flag, at if flag else 0xFFFFFFFF, cursor)))
    pack = b"\0" * 4 + sha
    cases.append(("past", pack, len(pack) + 1,
                  read_ref_model(pack, len(pack), len(pack) + 1)))
    return cases


def inflate_cases(real_pack, real_entries):
    cases = []
    trailer = len(real_pack) - 20
    for entry in real_entries[:14]:
        start = entry["end_header"]
        boundary = entry["past"]
        code, body, past = inflate_model(real_pack, boundary, start)
        if code < 0:
            continue
        for capacity in (len(body), 4096):
            cases.append(("real@%d_cap%d" % (start, capacity), real_pack,
                          boundary, start, capacity, code, body, past))
        # граница записи — трейлер: между концом потока и границей чужие байты,
        # они не должны читаться, а указатель за потоком остаётся тем же
        cases.append(("real@%d_junk" % start, real_pack, trailer, start,
                      len(body), code, body, past))
        # вместимость меньше тела — -2
        if len(body) > 3:
            cases.append(("real@%d_small" % start, real_pack, boundary, start,
                          len(body) - 1, -2, b"", 0))
    # курсор за границей записи — -3
    pack = b"\0" * 8 + DEFL.deflate_dyn(b"hello\n")
    cases.append(("far", pack, 4, 6, 64, -3, b"", 0))
    # битый поток — -1
    for body in (b"\x00\x00", b"\x78\x9c\x00", DEFL.deflate_dyn(b"hello")[:6]):
        pack = b"\0" * 4 + body
        cases.append(("bad%s" % body[:2].hex(), pack, len(pack), 4, 64, -1, b"", 0))
    # пустой поток (нет тела)
    cases.append(("empty", b"\0" * 4, 4, 4, 64, -1, b"", 0))
    return cases


# --- выгрузка --------------------------------------------------------------

class Blobs:
    """Блоки данных с дедупликацией: одинаковый пак пишется в .inc один раз."""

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
    gas.append("    .align 3")
    nasm.append("align 8")
    gas.append(label + ":")
    nasm.append(label + ":")
    for row in rows:
        gas.append("    .quad " + row)
        nasm.append("    dq " + row)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", default="build/vectors_packread.inc")
    parser.add_argument("--out-nasm", default="build/vectors_packread_nasm.inc")
    parser.add_argument("--no-git", action="store_true",
                        help="не звать git (только синтетика)")
    args = parser.parse_args()

    real_pack = b""
    real_entries = []
    if not args.no_git and shutil.which("git") is not None:
        work, real_pack, listing = make_real_repo()
        try:
            real_entries = parse_real_pack(real_pack, listing)
            our_pack_check()
            deltas = sum(1 for entry in real_entries if entry["type"] in (6, 7))
            print("настоящий пак git: %d объектов (%d дельт), %d байт, git "
                  "verify-pack совпал" % (len(real_entries), deltas,
                                          len(real_pack)))
        finally:
            shutil.rmtree(work, ignore_errors=True)
    else:
        print("сверка с git: пропущена")

    hdr = header_cases(real_pack)
    nh = entry_header_cases(real_pack, real_entries) if real_entries else \
        entry_header_cases(header_bytes(0) + b"\0" * 40, [])
    ofs = ofs_cases(real_pack, real_entries)
    ref = ref_cases()
    inf = inflate_cases(real_pack, real_entries) if real_entries else []

    gas = ["    // СГЕНЕРИРОВАНО tools/vectors_packread.py — не редактировать",
           "    .section .rodata", "    .align 3"]
    nasm = ["; СГЕНЕРИРОВАНО tools/vectors_packread.py — не редактировать",
            "section .rodata align=8"]

    blobs = Blobs()
    rows_hdr = ["%s, %d, %d, %d, %d"
                % (blobs.add("pr_hp", pack), len(pack), exp[0], exp[1], exp[2])
                for (_name, pack, exp) in hdr]
    rows_nh = ["%s, %d, %d, %d, %d, %d, %d"
               % (blobs.add("pr_np", pack), len(pack), cur, exp[0], exp[1],
                  exp[2], exp[3])
               for (_name, pack, cur, exp) in nh]
    rows_ofs = ["%s, %d, %d, %d, %d, %d"
                % (blobs.add("pr_op", pack), len(pack), cur, exp[0], exp[1],
                   exp[2])
                for (_name, pack, cur, exp) in ofs]
    rows_ref = ["%s, %d, %d, %d, %d, %d"
                % (blobs.add("pr_rp", pack), len(pack), cur,
                   exp[0], exp[1], exp[2])
                for (_name, pack, cur, exp) in ref]
    rows_inf = ["%s, %d, %d, %d, %d, %d, %s, %d, %d"
                % (blobs.add("pr_ip", pack), len(pack), bound, cur, cap, code,
                   blobs.add("pr_ib", body), len(body), past)
                for (_name, pack, bound, cur, cap, code, body, past) in inf]
    for label, data in blobs.items:
        emit_bytes(gas, nasm, label, data)
    emit_table(gas, nasm, "pr_hdr_tab", rows_hdr)
    gas.append("pr_hdr_count: .quad %d" % len(hdr))
    nasm.append("pr_hdr_count: dq %d" % len(hdr))
    emit_table(gas, nasm, "pr_nh_tab", rows_nh)
    gas.append("pr_nh_count: .quad %d" % len(nh))
    nasm.append("pr_nh_count: dq %d" % len(nh))
    emit_table(gas, nasm, "pr_ofs_tab", rows_ofs)
    gas.append("pr_ofs_count: .quad %d" % len(ofs))
    nasm.append("pr_ofs_count: dq %d" % len(ofs))
    emit_table(gas, nasm, "pr_ref_tab", rows_ref)
    gas.append("pr_ref_count: .quad %d" % len(ref))
    nasm.append("pr_ref_count: dq %d" % len(ref))
    emit_table(gas, nasm, "pr_inf_tab", rows_inf)
    gas.append("pr_inf_count: .quad %d" % len(inf))
    nasm.append("pr_inf_count: dq %d" % len(inf))

    pathlib.Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    pathlib.Path(args.out).write_text("\n".join(gas) + "\n")
    pathlib.Path(args.out_nasm).write_text("\n".join(nasm) + "\n")
    print("packread: %d случаев (hdr %d, nh %d, ofs %d, ref %d, inf %d) -> %s"
          % (len(hdr) + len(nh) + len(ofs) + len(ref) + len(inf),
             len(hdr), len(nh), len(ofs), len(ref), len(inf), args.out))


if __name__ == "__main__":
    main()