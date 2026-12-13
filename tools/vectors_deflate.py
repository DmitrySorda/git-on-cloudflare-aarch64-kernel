#!/usr/bin/env python3
"""Векторы сжатия (deflate) для aarch64-харнесса: build/vectors_deflate.inc.

Покрывается модуль 7б со стороны сжатия (src/deflate.S — порт
src/deflate.asm и src/huff.asm основного проекта: put_bits/put_huff/
put_literal/put_match, цепочки LZ77, lz_tokenize/lz_token_body, count_tokens,
build_clc, cost_fixed/cost_dynamic, emit_block/emit_dynamic, deflate_fixed,
deflate_dyn/deflate_dyn_lim/deflate_multi).

Модель повторяет x86-64 ядро буквально — иначе БАЙТЫ потока разойдутся:
хеш трёх байт 13 бит, цепочка hprev с кольцом по 32768 позиций, не больше
CHAIN_MAX=16 кандидатов, отложенное совпадение (lazy), занесение позиций
внутри совпадения в цепочки, устойчивая сортировка частот при построении
дерева (huff-модель из tools/vectors_huff.py) и выбор динамического блока по
стоимости в битах.

Три независимых проверки модели на этапе генерации:
  * zlib.decompress(ожидаемый поток) == вход — эталонный декодер zlib;
  * обратный разбор токенов битовым читателем модели;
  * константы LEN_BASE/LEN_EXTRA/DIST_BASE/DIST_EXTRA сверяются с текстом
    ../src/deflate.asm (если основной проект рядом).

Кроме .inc для GNU as пишется nasm-вариант того же набора данных — его
включает драйвер дифференциала tools/x86diff.asm.
"""
import argparse
import pathlib
import re
import zlib

from vectors_huff import huff_lengths_model, huff_codes_model

WINDOW = 32768
CHAIN_MAX = 16
LAZY_MAX = 258
TOK_MAX = 262144
LIT_N = 286
DIST_N = 30
MAX_BITS = 15
CLC_BITS = 7
CLC_N = 19
CLC_ORDER = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

LEN_BASE = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43,
            51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
LEN_EXTRA = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3,
             4, 4, 4, 4, 5, 5, 5, 5, 0]
DIST_BASE = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257,
             385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289,
             16385, 24577]
DIST_EXTRA = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8,
              9, 9, 10, 10, 11, 11, 12, 12, 13, 13]


# --- сверка констант с исходником x86-64 ----------------------------------

def x86_tables(x86dir):
    """Разбирает len_base/len_extra/dist_base/dist_extra из src/deflate.asm."""
    path = pathlib.Path(x86dir) / "src" / "deflate.asm"
    if not path.exists():
        return None
    text = path.read_text(encoding="utf-8")

    def numbers(label):
        block = text.split(label + ":")[1].split("\n", 1)[0]
        block = block.split(";")[0]
        return [int(item, 0) for item in re.findall(r"[-0-9]+", block)]

    return {
        "len_base": numbers("len_base"),
        "len_extra": numbers("len_extra"),
        "dist_base": numbers("dist_base"),
        "dist_extra": numbers("dist_extra"),
    }


def check_constants(x86dir):
    tables = x86_tables(x86dir)
    if tables is None:
        print("константы: SKIP — нет %s/src/deflate.asm" % x86dir)
        return False
    pairs = (("len_base", LEN_BASE), ("len_extra", LEN_EXTRA),
             ("dist_base", DIST_BASE), ("dist_extra", DIST_EXTRA))
    for name, own in pairs:
        if tables[name] != own:
            raise SystemExit("%s: модель %s != x86-64 %s"
                             % (name, own, tables[name]))
    return True


# --- битовый писатель (старший бит кода первым, биты значения младшим первым)

class BitWriter:
    def __init__(self):
        self.acc = 0
        self.nbits = 0
        self.out = bytearray()

    def put_bits(self, value, nbits):
        for index in range(nbits):
            bit = (value >> index) & 1
            self.acc |= bit << self.nbits
            self.nbits += 1
            while self.nbits >= 8:
                self.out.append(self.acc & 0xFF)
                self.acc >>= 8
                self.nbits -= 8

    def put_huff(self, code, length):
        rev = 0
        for index in range(length):
            rev = (rev << 1) | ((code >> index) & 1)
        self.put_bits(rev, length)

    def finish(self):
        """Дописывает неполный байт — как r14 в put_bits x86-64 ядра."""
        if self.nbits:
            self.out.append(self.acc & 0xFF)
            self.acc = 0
            self.nbits = 0
        return bytes(self.out)


def fixed_put_literal(writer, symbol):
    if symbol <= 143:
        writer.put_huff(symbol + 0x30, 8)
    elif symbol <= 255:
        writer.put_huff((symbol - 144) + 0x190, 9)
    elif symbol <= 279:
        writer.put_huff(symbol - 256, 7)
    else:
        writer.put_huff((symbol - 280) + 0xC0, 8)


def len_index(length):
    index = 0
    while True:
        if LEN_BASE[index] > length:
            break
        index += 1
        if index >= 29:
            break
    return index - 1


def dist_index(distance):
    index = 0
    while True:
        if DIST_BASE[index] > distance:
            break
        index += 1
        if index >= 30:
            break
    return index - 1


def fixed_put_match(writer, length, distance):
    index = len_index(length)
    fixed_put_literal(writer, index + 257)
    extra = LEN_EXTRA[index]
    if extra:
        writer.put_bits(length - LEN_BASE[index], extra)
    index = dist_index(distance)
    writer.put_huff(index, 5)
    extra = DIST_EXTRA[index]
    if extra:
        writer.put_bits(distance - DIST_BASE[index], extra)


# --- цепочки LZ77 ---------------------------------------------------------

class LZ:
    """hash_tab/hprev/best_len/best_dist x86-64 ядра (состояние в .bss)."""

    def __init__(self):
        self.hash_tab = [0] * 8192
        self.hprev = [0] * 32768
        self.best_len = 0
        self.best_dist = 0

    def reset(self):
        """"""
        self.hash_tab = [0] * 8192

    @staticmethod
    def hash_at(data, pos):
        return ((data[pos] << 8) ^ (data[pos + 1] << 4) ^ data[pos + 2]) & 8191

    def insert(self, data, pos):
        slot = self.hash_at(data, pos)
        self.hprev[pos & 32767] = self.hash_tab[slot]
        self.hash_tab[slot] = pos + 1

    def find(self, data, pos, end):
        self.best_len = 0
        self.best_dist = 0
        head = self.hash_tab[self.hash_at(data, pos)]
        if head == 0:
            return
        cand = head - 1
        chain_left = CHAIN_MAX
        while True:
            distance = pos - cand
            if distance == 0:
                return
            if distance > WINDOW:
                return
            remain = end - pos
            limit = LAZY_MAX if remain > LAZY_MAX else remain
            matched = 0
            while matched < limit and data[pos + matched] == data[cand + matched]:
                matched += 1
            if matched > self.best_len:
                self.best_len = matched
                self.best_dist = distance
                if matched == LAZY_MAX:
                    return
            chain_left -= 1
            if chain_left == 0:
                return
            link = self.hprev[cand & 32767]
            if link == 0:
                return
            previous = cand
            cand = link - 1
            if cand >= previous:
                return


def tokenize(data, start, end, lz, reset):
    """lz_token_body x86-64 ядра: token[] от start до end (абсолютные позиции)."""
    if reset:
        lz.reset()
    tokens = []
    pos = start
    while pos < end:
        if end - pos < 3:
            tokens.append(data[pos])
            pos += 1
            continue
        lz.find(data, pos, end)
        best_len = lz.best_len
        if best_len < 3:
            lz.insert(data, pos)
            tokens.append(data[pos])
            pos += 1
            continue
        literal = False
        if best_len < LAZY_MAX and end - pos >= 4:
            saved_len = best_len
            saved_dist = lz.best_dist
            lz.find(data, pos + 1, end)
            next_len = lz.best_len
            lz.best_len = saved_len
            lz.best_dist = saved_dist
            if next_len > saved_len:
                literal = True
        if literal:
            lz.insert(data, pos)
            tokens.append(data[pos])
            pos += 1
            continue
        lz.insert(data, pos)
        tokens.append(0x80000000 | (lz.best_len << 16) | lz.best_dist)
        offset = 1
        while offset < lz.best_len:
            if end - (pos + offset) < 3:
                break
            lz.insert(data, pos + offset)
            offset += 1
        pos += lz.best_len
    return tokens


# --- частоты, дерево, коды, заголовок блока -------------------------------

def count_tokens(tokens):
    freq_lit = [0] * LIT_N
    freq_dist = [0] * DIST_N
    extra_bits = 0
    for token in tokens:
        if token & 0x80000000:
            length = (token >> 16) & 0x7FFF
            distance = token & 0xFFFF
            index = len_index(length)
            freq_lit[index + 257] += 1
            extra_bits += LEN_EXTRA[index]
            index = dist_index(distance)
            freq_dist[index] += 1
            extra_bits += DIST_EXTRA[index]
        else:
            freq_lit[token] += 1
    freq_lit[256] += 1
    return freq_lit, freq_dist, extra_bits


def build_tables(freq_lit, freq_dist):
    lens_lit = huff_lengths_model(freq_lit, MAX_BITS)
    code_lit = huff_codes_model(lens_lit)
    lens_dist = huff_lengths_model(freq_dist, MAX_BITS)
    code_dist = huff_codes_model(lens_dist)
    return lens_lit, code_lit, lens_dist, code_dist


def build_clc(lens_lit, lens_dist):
    """build_clc x86-64 ядра: hlit, hdist, hclen, длины кодов длин и коды."""
    hlit = 285
    while hlit > 256 and lens_lit[hlit] == 0:
        hlit -= 1
    hdist = 29
    while hdist != 0 and lens_dist[hdist] == 0:
        hdist -= 1
    cl_freq = [0] * CLC_N
    for index in range(hlit + 1):
        cl_freq[lens_lit[index]] += 1
    for index in range(hdist + 1):
        cl_freq[lens_dist[index]] += 1
    lens_clc = huff_lengths_model(cl_freq, CLC_BITS)
    code_clc = huff_codes_model(lens_clc)
    hclen = 18
    while hclen > 3 and lens_clc[CLC_ORDER[hclen]] == 0:
        hclen -= 1
    hclen += 1
    return hlit, hdist, hclen, lens_clc, code_clc


def cost_fixed(freq_lit, freq_dist):
    total = 0
    for index in range(LIT_N):
        count = freq_lit[index]
        if not count:
            continue
        if index <= 143:
            bits = 8
        elif index <= 255:
            bits = 9
        elif index <= 279:
            bits = 7
        else:
            bits = 8
        if index >= 257:
            bits += LEN_EXTRA[index - 257]
        total += count * bits
    for index in range(DIST_N):
        count = freq_dist[index]
        if not count:
            continue
        total += count * (5 + DIST_EXTRA[index])
    return total + 3


def cost_dynamic(freq_lit, freq_dist, lens_lit, lens_dist, hlit, hdist, hclen,
                 lens_clc):
    total = hclen * 3 + 17
    for index in range(hlit + 1):
        total += lens_clc[lens_lit[index]]
    for index in range(hdist + 1):
        total += lens_clc[lens_dist[index]]
    for index in range(LIT_N):
        count = freq_lit[index]
        if not count:
            continue
        bits = lens_lit[index]
        if index >= 257:
            bits += LEN_EXTRA[index - 257]
        total += count * bits
    for index in range(DIST_N):
        count = freq_dist[index]
        if not count:
            continue
        total += count * (lens_dist[index] + DIST_EXTRA[index])
    return total


def emit_dynamic_block(writer, tokens, tables, bfinal):
    lens_lit, code_lit, lens_dist, code_dist = tables
    hlit, hdist, hclen, lens_clc, code_clc = build_clc(lens_lit, lens_dist)
    writer.put_bits(bfinal, 1)            # BFINAL
    writer.put_bits(2, 2)                 # BTYPE = 10
    writer.put_bits(hlit - 256, 5)        # HLIT
    writer.put_bits(hdist, 5)             # HDIST
    writer.put_bits(hclen - 4, 4)         # HCLEN
    for index in range(hclen):
        value = CLC_ORDER[index]
        writer.put_bits(lens_clc[value], 3)
    for index in range(hlit + 1):
        writer.put_huff(code_clc[lens_lit[index]], lens_clc[lens_lit[index]])
    for index in range(hdist + 1):
        writer.put_huff(code_clc[lens_dist[index]], lens_clc[lens_dist[index]])
    for token in tokens:
        if token & 0x80000000:
            length = (token >> 16) & 0x7FFF
            distance = token & 0xFFFF
            index = len_index(length)
            symbol = index + 257
            writer.put_huff(code_lit[symbol], lens_lit[symbol])
            extra = LEN_EXTRA[index]
            if extra:
                writer.put_bits(length - LEN_BASE[index], extra)
            index = dist_index(distance)
            writer.put_huff(code_dist[index], lens_dist[index])
            extra = DIST_EXTRA[index]
            if extra:
                writer.put_bits(distance - DIST_BASE[index], extra)
        else:
            writer.put_huff(code_lit[token], lens_lit[token])
    writer.put_huff(code_lit[256], lens_lit[256])


def adler_trailer(data):
    value = zlib.adler32(data) & 0xFFFFFFFF
    return bytes(((value >> 24) & 0xFF, (value >> 16) & 0xFF,
                  (value >> 8) & 0xFF, value & 0xFF))


def zlib_header():
    return bytes((0x78, 0x01))


# --- три режима сжатия ----------------------------------------------------

def deflate_fixed(data, lz=None):
    if lz is None:
        lz = LZ()
    tokens = tokenize(data, 0, len(data), lz, True)
    writer = BitWriter()
    writer.put_bits(1, 1)
    writer.put_bits(1, 2)
    for token in tokens:
        if token & 0x80000000:
            fixed_put_match(writer, (token >> 16) & 0x7FFF, token & 0xFFFF)
        else:
            fixed_put_literal(writer, token)
    fixed_put_literal(writer, 256)
    body = writer.finish()
    return zlib_header() + body + adler_trailer(data)


def deflate_dyn_lim(data, limit):
    if not data:
        return deflate_fixed(data)
    if len(data) <= limit:
        lz = LZ()
        tokens = tokenize(data, 0, len(data), lz, True)
        if not tokens:
            return deflate_fixed(data)
        freq_lit, freq_dist, _extra = count_tokens(tokens)
        tables = build_tables(freq_lit, freq_dist)
        lens_lit, _code_lit, lens_dist, _code_dist = tables
        hlit, hdist, hclen, lens_clc, _code_clc = build_clc(lens_lit, lens_dist)
        fix = cost_fixed(freq_lit, freq_dist)
        dyn = cost_dynamic(freq_lit, freq_dist, lens_lit, lens_dist, hlit,
                           hdist, hclen, lens_clc)
        if dyn >= fix:
            return deflate_fixed(data)
        writer = BitWriter()
        emit_dynamic_block(writer, tokens, tables, 1)
        body = writer.finish()
        return zlib_header() + body + adler_trailer(data)
    return deflate_multi(data, limit)


def deflate_multi(data, limit):
    """Несколько динамических блоков по limit байт (deflate_multi)."""
    lz = LZ()
    lz.reset()
    writer = BitWriter()
    if not data:
        writer.put_bits(1, 1)
        writer.put_bits(1, 2)
        fixed_put_literal(writer, 256)
        return zlib_header() + writer.finish() + adler_trailer(data)
    pos = 0
    while pos < len(data):
        size = len(data) - pos
        if size > limit:
            size = limit
        tokens = tokenize(data, pos, pos + size, lz, False)
        freq_lit, freq_dist, _extra = count_tokens(tokens)
        tables = build_tables(freq_lit, freq_dist)
        final = 1 if pos + size >= len(data) else 0
        emit_dynamic_block(writer, tokens, tables, final)
        pos += size
    return zlib_header() + writer.finish() + adler_trailer(data)


def deflate_dyn(data):
    """deflate_dyn: предел блока = TOK_MAX (262144)."""
    return deflate_dyn_lim(data, TOK_MAX)


# --- набор входов ---------------------------------------------------------

def rule_bytes(count):
    """data[i] = (i*37+11) & 0xFF — тот же генератор, что в харнессе и драйверах."""
    return bytes((index * 37 + 11) & 0xFF for index in range(count))


def lcg_bytes(count, seed=12345):
    """Псевдослучайные байты: x = x*1103515245+12345, берётся (x>>16)&0xFF."""
    out = bytearray()
    state = seed & 0xFFFFFFFF
    for _ in range(count):
        state = (state * 1103515245 + 12345) & 0xFFFFFFFF
        out.append((state >> 16) & 0xFF)
    return bytes(out)


def corpus_bytes():
    return b"".join(b"commit %d: delta corpus line %d payload\n" % (i, i)
                    for i in range(1, 25))


def build_inputs():
    text = corpus_bytes()
    inputs = [
        ("empty", b""),
        ("one", b"A"),
        ("two", b"AB"),
        ("three", b"ABC"),
        ("byte0", bytes(1)),
        ("four", b"ABCD"),
        ("period7", b"abcdefg" * 200),
        ("fff1000", bytes([0xFF]) * 1000),
        ("ff256", bytes([0xFF]) * 256),
        ("rule100", rule_bytes(100)),
        ("rule1000", rule_bytes(1000)),
        ("digits1k", b"0123456789" * 100),
        ("two_halves", rule_bytes(512) + bytes(512)),
        ("dense256", bytes(range(256))),
        ("rule55", rule_bytes(55)),
        ("rule56", rule_bytes(56)),
        ("rule63", rule_bytes(63)),
        ("rule64", rule_bytes(64)),
        ("rule65", rule_bytes(65)),
        ("text", text),
        ("delta_text", text + b"".join(b"commit %d: delta corpus line %d payload\n"
                                       % (i, i) for i in range(20, 40))),
        ("aaa1000", b"A" * 1000),
        ("zeros4096", bytes(4096)),
        ("abc900", b"abc" * 300),
        ("all256", bytes(range(256)) * 2),
        ("random1024", lcg_bytes(1024)),
        ("mixed", rule_bytes(1000) + b"A" * 500 + corpus_bytes()),
        ("rule32767", rule_bytes(32767)),
        ("rule32768", rule_bytes(32768)),
        ("rule65535", rule_bytes(65535)),
        ("rule65536", rule_bytes(65536)),
        ("zeros65536", bytes(65536)),
        ("aaa65536", b"AB" * 32768),
    ]
    return inputs


def build_vectors(min_limit=4096, small_limit=100):
    vectors = []
    for name, data in build_inputs():
        fixed = deflate_fixed(data)
        dyn = deflate_dyn(data)
        multi = deflate_dyn_lim(data, min_limit)
        multi2 = deflate_dyn_lim(data, small_limit)
        for label, stream in (("fixed", fixed), ("dyn", dyn),
                              ("multi", multi), ("multi2", multi2)):
            if zlib.decompress(stream) != data:
                raise SystemExit("%s/%s: zlib не разжал поток обратно (%d байт)"
                                 % (name, label, len(stream)))
        vectors.append({
            "name": name,
            "data": data,
            "fixed": fixed,
            "dyn": dyn,
            "multi": multi,
            "multi2": multi2,
            "limit": min_limit,
            "limit2": small_limit,
        })
        print("%-12s вход=%6d фикс=%6d дин=%6d мног=%6d малый=%6d"
              % (name, len(data), len(fixed), len(dyn), len(multi),
                 len(multi2)))
    return vectors


# --- выгрузка -------------------------------------------------------------

def emit_gas_bytes(lines, label, data):
    lines.append(label + ":")
    if not data:
        lines.append("    .byte 0")
        return
    for offset in range(0, len(data), 16):
        lines.append("    .byte " +
                     ", ".join("0x%02X" % byte for byte in data[offset:offset + 16]))


def emit_nasm_bytes(lines, label, data):
    lines.append(label + ":")
    if not data:
        lines.append("    db 0")
        return
    for offset in range(0, len(data), 16):
        lines.append("    db " +
                     ", ".join("0x%02X" % byte for byte in data[offset:offset + 16]))


def emit_gas_quads(lines, label, values):
    lines.append(label + ":")
    if not values:
        lines.append("    .quad 0")
        return
    for offset in range(0, len(values), 4):
        lines.append("    .quad " +
                     ", ".join("%d" % value for value in values[offset:offset + 4]))


def emit_nasm_quads(lines, label, values):
    lines.append(label + ":")
    if not values:
        lines.append("    dq 0")
        return
    for offset in range(0, len(values), 4):
        lines.append("    dq " +
                     ", ".join("%d" % value for value in values[offset:offset + 4]))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", default="build/vectors_deflate.inc")
    parser.add_argument("--out-nasm", default="build/vectors_deflate_nasm.inc")
    parser.add_argument("--x86dir", default="..")
    parser.add_argument("--limit", type=int, default=4096)
    args = parser.parse_args()

    check_constants(args.x86dir)
    vectors = build_vectors(args.limit)

    gas = ["    // СГЕНЕРИРОВАНО tools/vectors_deflate.py — не редактировать",
           "    .section .rodata", "    .align 3"]
    nasm = ["; СГЕНЕРИРОВАНО tools/vectors_deflate.py — не редактировать",
            "section .rodata align=8"]
    rows = []
    for index, vector in enumerate(vectors):
        name = vector["name"]
        gas.append("    // %s: вход %d байт" % (name, len(vector["data"])))
        nasm.append("; %s: вход %d байт" % (name, len(vector["data"])))
        emit_gas_bytes(gas, "defl_in_%d" % index, vector["data"])
        emit_gas_bytes(gas, "defl_fix_%d" % index, vector["fixed"])
        emit_gas_bytes(gas, "defl_dyn_%d" % index, vector["dyn"])
        emit_gas_bytes(gas, "defl_mul_%d" % index, vector["multi"])
        emit_gas_bytes(gas, "defl_mul2_%d" % index, vector["multi2"])
        emit_nasm_bytes(nasm, "defl_in_%d" % index, vector["data"])
        emit_nasm_bytes(nasm, "defl_fix_%d" % index, vector["fixed"])
        emit_nasm_bytes(nasm, "defl_dyn_%d" % index, vector["dyn"])
        emit_nasm_bytes(nasm, "defl_mul_%d" % index, vector["multi"])
        emit_nasm_bytes(nasm, "defl_mul2_%d" % index, vector["multi2"])
        rows.append("    .quad defl_in_%d, %d, defl_fix_%d, %d, defl_dyn_%d, "
                    "%d, defl_mul_%d, %d, %d, defl_mul2_%d, %d, %d"
                    % (index, len(vector["data"]), index, len(vector["fixed"]),
                       index, len(vector["dyn"]), index, len(vector["multi"]),
                       vector["limit"], index, len(vector["multi2"]),
                       vector["limit2"]))
    gas.append("    .align 3")
    gas.append("defl_tab:")
    gas.extend(rows)
    gas.append("defl_count: .quad %d" % len(vectors))
    nasm.append("align 8")
    nasm.append("defl_tab:")
    for index, vector in enumerate(vectors):
        nasm.append("    dq defl_in_%d, %d, defl_fix_%d, %d, defl_dyn_%d, %d, "
                    "defl_mul_%d, %d, %d, defl_mul2_%d, %d, %d"
                    % (index, len(vector["data"]), index, len(vector["fixed"]),
                       index, len(vector["dyn"]), index, len(vector["multi"]),
                       vector["limit"], index, len(vector["multi2"]),
                       vector["limit2"]))
    nasm.append("defl_count: dq %d" % len(vectors))

    pathlib.Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    pathlib.Path(args.out).write_text("\n".join(gas) + "\n")
    pathlib.Path(args.out_nasm).write_text("\n".join(nasm) + "\n")
    runs = 4 * len(vectors)
    print("deflate: %d входов, %d прогонов (fixed/dyn/multi/multi2) -> %s, %s"
          % (len(vectors), runs, args.out, args.out_nasm))


if __name__ == "__main__":
    main()
