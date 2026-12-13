#!/usr/bin/env python3
"""Векторы разжатия (inflate) для aarch64-харнесса: build/vectors_inflate.inc.

Покрывается модуль 7б со стороны разжатия (src/inflate.S — порт
src/inflate.asm основного проекта): блоки BTYPE=00/01/10, обрезка потока,
NLEN, коды Хаффмана, расстояния, Adler-32, коды inf_err 1..9 и предел
раскрытия inflate_lim.

Потоки берутся из трёх источников:
  * zlib (настоящий компрессор): stored (level 0), fixed (Z_FIXED), динамические
    (уровни 1/6/9), смешанные (Z_SYNC_FLUSH на частях);
  * обрезка: поток режется на каждом байте в первых 64 байтах;
  * руками собранные битые потоки: BTYPE=3, NLEN не сошёлся, неверный Adler,
    код 286/287 в фиксированном блоке, алфавит расстояний без длин, плохой
    заголовок zlib (CM, CINFO, FDICT, FCHECK), расстояние больше выданного;
  * фаззинг: 200+ случайных потоков (случайные байты, побитые биты, обрезки).

Запись таблицы — 12 quad (96 байт):
  0  поток                   1  длина потока
  2  ожидаемый вывод          3  длина ожидаемого вывода
  4  ожидаемый код возврата   5  ожидаемый inf_err
  6  вместимость inflate_lim (0 — случай не проверяется через предел)
  7  ожидаемый код возврата lim
  8  ожидаемый inf_err lim
  9  сколько байт lim обязан записать (0xFFFFFFFF — байты не сверять)
  10 сколько байт сверять у inflate (0 — только инварианты rv/err)
  11 резерв

Ожидаемый код возврата 0x7FFFFFFF — «поведение не предсказывается»: харнесс
проверяет только инварианты (rv >= 0 => inf_err == 0; rv == -1 => inf_err 1..8;
rv == -2 => inf_err == 9). Точное совпадение с x86-64 ядром на этих же потоках
проверяет make diff-x86.

Самопроверки на этапе генерации: каждый поток, объявленный годным, разжимается
zlib.decompress и сверяется с входом; обрезанные потоки zlib отвергает.
"""
import argparse
import pathlib
import zlib

RV_UNKNOWN = 0x7FFFFFFF
NO_CHECK = 0xFFFFFFFF


# --- помощники ------------------------------------------------------------

def rule_bytes(count):
    return bytes((index * 37 + 11) & 0xFF for index in range(count))


def lcg_bytes(count, seed=12345):
    out = bytearray()
    state = seed & 0xFFFFFFFF
    for _ in range(count):
        state = (state * 1103515245 + 12345) & 0xFFFFFFFF
        out.append((state >> 16) & 0xFF)
    return bytes(out)


def corpus_bytes():
    return b"".join(b"commit %d: delta corpus line %d payload\n" % (i, i)
                    for i in range(1, 25))


class BitWriter:
    """Битовый писатель DEFLATE: значение младшим битом вперёд."""

    def __init__(self):
        self.acc = 0
        self.nbits = 0
        self.out = bytearray()

    def bits(self, value, count):
        for index in range(count):
            bit = (value >> index) & 1
            self.acc |= bit << self.nbits
            self.nbits += 1
            while self.nbits >= 8:
                self.out.append(self.acc & 0xFF)
                self.acc >>= 8
                self.nbits -= 8

    def huff(self, code, length):
        rev = 0
        for index in range(length):
            rev = (rev << 1) | ((code >> index) & 1)
        self.bits(rev, length)

    def finish(self):
        if self.nbits:
            self.out.append(self.acc & 0xFF)
            self.acc = 0
            self.nbits = 0
        return bytes(self.out)


def adler_bytes(data):
    value = zlib.adler32(data) & 0xFFFFFFFF
    return bytes(((value >> 24) & 0xFF, (value >> 16) & 0xFF,
                  (value >> 8) & 0xFF, value & 0xFF))


def zlib_stream(body, data):
    return b"\x78\x01" + body + adler_bytes(data)


# --- сборка случаев -------------------------------------------------------

class Vectors:
    def __init__(self):
        self.cases = []
        self.blobs = []                 # уникальные массивы байт
        self.blob_index = {}

    def blob(self, data):
        """Возвращает номер массива в пуле (одинаковые байты — один номер)."""
        key = bytes(data)
        if key not in self.blob_index:
            self.blob_index[key] = len(self.blobs)
            self.blobs.append(key)
        return self.blob_index[key]

    def add(self, name, stream, out, rv, err, cap=0, caprv=0, caperr=0,
            capoutlen=NO_CHECK, checklen=None):
        if checklen is None:
            checklen = len(out) if rv >= 0 and rv != RV_UNKNOWN else 0
        self.cases.append({
            "name": name, "stream": stream, "out": out, "rv": rv, "err": err,
            "cap": cap, "caprv": caprv, "caperr": caperr,
            "capoutlen": capoutlen, "checklen": checklen,
        })

    def add_ok(self, name, stream, data, cap=None):
        """Годный поток: полный вывод, плюс прогон с пределом вместимости."""
        if cap is None:
            cap = len(data)
        self.add(name, stream, data, len(data), 0, cap, len(data), 0,
                 len(data), len(data))

    def add_ok_tight(self, name, stream, data):
        """Годный поток, но вместимости на байт меньше — -2/inf_err 9."""
        self.add(name, stream, data, len(data), 0, max(len(data) - 1, 0),
                 -2, 9, NO_CHECK, len(data))

    def add_fail(self, name, stream, rv, err, out=b"", checklen=0):
        self.add(name, stream, out, rv, err, 0, 0, 0, NO_CHECK, checklen)

    def add_fuzz(self, name, stream, cap=None):
        self.add(name, stream, b"", RV_UNKNOWN, 0, 0, 0, 0, NO_CHECK, 0)


def zlib_cases(vectors):
    corpus = corpus_bytes()
    datas = [
        ("empty", b""),
        ("one", b"A"),
        ("rule55", rule_bytes(55)),
        ("rule56", rule_bytes(56)),
        ("rule63", rule_bytes(63)),
        ("rule64", rule_bytes(64)),
        ("rule65", rule_bytes(65)),
        ("corpus", corpus),
        ("rule1024", rule_bytes(1024)),
        ("random1024", lcg_bytes(1024)),
        ("aaa1000", b"A" * 1000),
        ("zeros4096", bytes(4096)),
        ("ab65536", b"AB" * 32768),
        ("rule32767", rule_bytes(32767)),
        ("rule32768", rule_bytes(32768)),
        ("rule65535", rule_bytes(65535)),
    ]
    big = ("ab65536", "rule32767", "rule32768", "rule65535")
    for level, only in ((0, ("empty", "one", "corpus", "rule65535", "ab65536",
                             "zeros4096")),
                        (1, ("corpus", "random1024")),
                        (6, None),
                        (9, ("corpus", "random1024"))):
        for name, data in datas:
            if only is not None and name not in only:
                continue
            if level != 6 and name in ("rule32767", "rule32768"):
                continue
            stream = zlib.compress(data, level)
            if zlib.decompress(stream) != data:
                raise SystemExit("%s/%d: zlib не разжал свой же поток"
                                 % (name, level))
            vectors.add_ok("zlib%d/%s" % (level, name), stream, data)
            if len(data) > 0:
                vectors.add_ok_tight("zlib%d/%s-tight" % (level, name),
                                     stream, data)
    # фиксированные блоки (стратегия Z_FIXED)
    for name, data in datas:
        if name not in ("corpus", "rule1024", "random1024", "rule55",
                        "zeros4096"):
            continue
        comp = zlib.compressobj(6, zlib.DEFLATED, 15, 8, zlib.Z_FIXED)
        stream = comp.compress(data) + comp.flush()
        if zlib.decompress(stream) != data:
            raise SystemExit("Z_FIXED/%s: zlib не разжал поток" % name)
        vectors.add_ok("fixed/%s" % name, stream, data)
    # смешанные блоки: несколько блоков в одном потоке (Z_SYNC_FLUSH)
    for name, data in (("corpus", corpus), ("rule1024", rule_bytes(1024)),
                       ("ab65536", b"AB" * 32768)):
        comp = zlib.compressobj(6)
        stream = bytearray()
        step = max(1, len(data) // 5)
        for start in range(0, len(data), step):
            stream += comp.compress(data[start:start + step])
            stream += comp.flush(zlib.Z_SYNC_FLUSH)
        stream += comp.flush()
        stream = bytes(stream)
        if zlib.decompress(stream) != data:
            raise SystemExit("mixed/%s: zlib не разжал поток" % name)
        vectors.add_ok("mixed/%s" % name, stream, data)
    return corpus


def truncation_cases(vectors, corpus):
    stream = zlib.compress(corpus, 9)
    for cut in range(0, 64):
        if cut >= len(stream):
            break
        piece = stream[:cut]
        try:
            zlib.decompress(piece)
            raise SystemExit("обрезка %d: zlib неожиданно разжал" % cut)
        except zlib.error:
            pass
        rv, err = -1, (1 if cut < 2 else 4)
        vectors.add("trunc/%02d" % cut, piece, b"", rv, err)


def handcrafted_cases(vectors):
    data = b"hello hello hello"
    body = BitWriter()
    body.bits(1, 1)                  # BFINAL
    body.bits(1, 2)                  # BTYPE = 01 (фиксированный)
    # литералы h..o по фиксированным кодам: 8 бит, код = символ + 0x30
    for byte in data:
        body.huff(byte + 0x30, 8)
    body.huff(0, 7)                  # 256 — конец блока (код 0, 7 бит)
    fixed = zlib_stream(body.finish(), data)
    if zlib.decompress(fixed) != data:
        raise SystemExit("ручной фиксированный блок: zlib не разжал")
    vectors.add_ok("craft/fixed", fixed, data)

    # BTYPE = 3
    bad = BitWriter()
    bad.bits(1, 1)
    bad.bits(3, 2)
    vectors.add_fail("craft/btype3", zlib_stream(bad.finish(), b""), -1, 2)

    # stored: LEN=5, NLEN не равен ~LEN
    stored = bytearray(b"\x78\x01")
    stored += b"\x01" + b"\x05\x00" + b"\x05\x00" + b"abcde"
    stored += adler_bytes(b"abcde")
    vectors.add_fail("craft/nlen", bytes(stored), -1, 3)
    # stored: LEN=0 (пустой блок) — законный поток
    empty_stored = bytearray(b"\x78\x01")
    empty_stored += b"\x01" + b"\x00\x00" + b"\xff\xff"
    empty_stored += adler_bytes(b"")
    if zlib.decompress(bytes(empty_stored)) != b"":
        raise SystemExit("stored LEN=0: zlib не разжал")
    vectors.add_ok("craft/stored0", bytes(empty_stored), b"")

    # неверный Adler: последние четыре байта испорчены
    broken = bytearray(fixed)
    broken[-1] ^= 0xFF
    vectors.add_fail("craft/adler", bytes(broken), -1, 7, data, len(data))
    broken = bytearray(fixed)
    broken[-4] ^= 0x01
    vectors.add_fail("craft/adler_hi", bytes(broken), -1, 7, data, len(data))

    # расстояние больше выданного: первый же символ — совпадение (длина 3,
    # расстояние 1) на пустом выводе
    far = BitWriter()
    far.bits(1, 1)
    far.bits(1, 2)
    far.huff(1, 7)                   # 257 (длина 3, без лишних бит), код 1
    far.huff(0, 5)                   # символ расстояния 0 -> расстояние 1
    vectors.add_fail("craft/dist_far", zlib_stream(far.finish(), b""), -1, 6)

    # символ 286 в фиксированном блоке — за пределами алфавита
    high = BitWriter()
    high.bits(1, 1)
    high.bits(1, 2)
    high.huff(0xC6, 8)               # 280..287: код = (символ-280)+0xC0
    vectors.add_fail("craft/sym286", zlib_stream(high.finish(), b""), -1, 5)
    high2 = BitWriter()
    high2.bits(1, 1)
    high2.bits(1, 2)
    high2.huff(0xC7, 8)              # 287
    vectors.add_fail("craft/sym287", zlib_stream(high2.finish(), b""), -1, 5)

    # динамический блок, у алфавита расстояний все длины нулевые
    dyn = BitWriter()
    dyn.bits(1, 1)
    dyn.bits(2, 2)
    dyn.bits(1, 5)                   # HLIT = 258 кодов (0..257)
    dyn.bits(0, 5)                   # HDIST = 1 код
    dyn.bits(14, 4)                  # HCLEN = 18 (индексы 0..17)
    cl_lens = [0] * 19
    cl_lens[0] = 1                   # значение длины 0
    cl_lens[1] = 1                   # значение длины 1
    order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
    for index in range(18):
        dyn.bits(cl_lens[order[index]], 3)
    # длины литералов: 0..255 — нули, 256 и 257 — по единице
    for symbol in range(258):
        dyn.bits(1 if symbol >= 256 else 0, 1)
    dyn.bits(0, 1)                   # единственная длина расстояния — 0
    dyn.huff(1, 1)                   # символ 257 (совпадение) — код 1
    dyn.finish()
    body = dyn.out + bytes(8)        # биты на неудачный разбор расстояния
    vectors.add_fail("craft/dist_nolens", zlib_stream(bytes(body), b""), -1, 5)

    # плохой заголовок zlib
    vectors.add_fail("craft/hdr_empty", b"", -1, 1)
    vectors.add_fail("craft/hdr_short", b"\x78", -1, 1)
    vectors.add_fail("craft/hdr_cm", b"\x77\x01" + body, -1, 1)
    vectors.add_fail("craft/hdr_cinfo", b"\x88\x01" + body, -1, 1)
    vectors.add_fail("craft/hdr_fdict", b"\x78\x21" + body, -1, 1)
    streams = []
    for flg in range(256):
        if (0x78 * 256 + flg) % 31 != 0:
            streams.append(bytes((0x78, flg)))
            break
    if streams:
        vectors.add_fail("craft/hdr_fcheck", streams[0] + body, -1, 1)


def fuzz_cases(vectors, corpus):
    base = zlib.compress(corpus, 6)
    count = 0
    # случайные байты
    for length in range(0, 40):
        vectors.add_fuzz("fuzz/rand%02d" % length,
                         lcg_bytes(length, seed=1000 + length))
        count += 1
    for length in (60, 80, 120, 200):
        vectors.add_fuzz("fuzz/rand%d" % length,
                         lcg_bytes(length, seed=2000 + length))
        count += 1
    # побитые биты законного потока
    for index in range(len(base)):
        mutated = bytearray(base)
        mutated[index] ^= 1 << (index % 8)
        vectors.add_fuzz("fuzz/flip%02d" % index, bytes(mutated))
        count += 1
    # обрезки во второй половине потока
    for cut in range(64, len(base), max(1, len(base) // 60)):
        vectors.add_fuzz("fuzz/cut%03d" % cut, base[:cut])
        count += 1
    # испорченный трейлер Adler-32: и побитово, и «плюс единица»
    for index in range(16):
        mutated = bytearray(base)
        mutated[len(base) - 4 + (index % 4)] ^= 1 << (index % 8)
        vectors.add_fuzz("fuzz/adler%02d" % index, bytes(mutated))
        count += 1
    for index in range(8):
        mutated = bytearray(base)
        value = int.from_bytes(mutated[-4:], "big")
        mutated[-4:] = ((value + 1 + index) & 0xFFFFFFFF).to_bytes(4, "big")
        vectors.add_fuzz("fuzz/adler_inc%02d" % index, bytes(mutated))
        count += 1
    # случайные байты после годного заголовка
    for index in range(30):
        vectors.add_fuzz("fuzz/tail%02d" % index,
                         b"\x78\x01" + lcg_bytes(6 + index * 3, seed=3000 + index))
        count += 1
    # два блока в одном потоке, второй испорчен
    comp = zlib.compressobj(6)
    part = comp.compress(corpus) + comp.flush(zlib.Z_SYNC_FLUSH)
    for index in range(20):
        vectors.add_fuzz("fuzz/blocks%02d" % index,
                         part + lcg_bytes(4 + index, seed=4000 + index))
        count += 1
    return count


# --- выгрузка -------------------------------------------------------------

def emit_gas_bytes(lines, label, data):
    lines.append(label + ":")
    if not data:
        lines.append("    .byte 0")
        return
    for offset in range(0, len(data), 16):
        lines.append("    .byte " + ", ".join("0x%02X" % b
                                              for b in data[offset:offset + 16]))


def emit_nasm_bytes(lines, label, data):
    lines.append(label + ":")
    if not data:
        lines.append("    db 0")
        return
    for offset in range(0, len(data), 16):
        lines.append("    db " + ", ".join("0x%02X" % b
                                           for b in data[offset:offset + 16]))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", default="build/vectors_inflate.inc")
    parser.add_argument("--out-nasm", default="build/vectors_inflate_nasm.inc")
    args = parser.parse_args()

    vectors = Vectors()
    corpus = zlib_cases(vectors)
    truncation_cases(vectors, corpus)
    handcrafted_cases(vectors)
    fuzz = fuzz_cases(vectors, corpus)

    gas = ["    // СГЕНЕРИРОВАНО tools/vectors_inflate.py — не редактировать",
           "    .section .rodata", "    .align 3"]
    nasm = ["; СГЕНЕРИРОВАНО tools/vectors_inflate.py — не редактировать",
            "section .rodata align=8"]
    rows_gas = []
    rows_nasm = []
    for index, case in enumerate(vectors.cases):
        case["s_idx"] = vectors.blob(case["stream"])
        case["o_idx"] = vectors.blob(case["out"])
    for index, blob in enumerate(vectors.blobs):
        emit_gas_bytes(gas, "inf_b_%d" % index, blob)
        emit_nasm_bytes(nasm, "inf_b_%d" % index, blob)
    for index, case in enumerate(vectors.cases):
        row = ("inf_b_%d, %d, inf_b_%d, %d, %d, %d, %d, %d, %d, %d, %d, 0"
               % (case["s_idx"], len(case["stream"]), case["o_idx"],
                  len(case["out"]), case["rv"], case["err"], case["cap"],
                  case["caprv"], case["caperr"], case["capoutlen"],
                  case["checklen"]))
        rows_gas.append("    .quad " + row)
        rows_nasm.append("    dq " + row)
    gas.append("    .align 3")
    gas.append("inf_tab:")
    gas.extend(rows_gas)
    gas.append("inf_count: .quad %d" % len(vectors.cases))
    nasm.append("align 8")
    nasm.append("inf_tab:")
    nasm.extend(rows_nasm)
    nasm.append("inf_count: dq %d" % len(vectors.cases))

    pathlib.Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    pathlib.Path(args.out).write_text("\n".join(gas) + "\n")
    pathlib.Path(args.out_nasm).write_text("\n".join(nasm) + "\n")
    print("inflate: %d случаев (из них фаззинг %d) -> %s, %s"
          % (len(vectors.cases), fuzz, args.out, args.out_nasm))


if __name__ == "__main__":
    main()
