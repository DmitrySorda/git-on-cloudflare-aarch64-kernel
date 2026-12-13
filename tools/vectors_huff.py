#!/usr/bin/env python3
"""Векторы Хаффмана для aarch64-харнесса: build/vectors_huff.inc.

Покрывается модуль 7а (src/huff.S — порт huff_lengths/huff_codes/huff_pick_min
из ../src/huff.asm): построение длин кодов по частотам и канонических кодов.

Модель повторяет алгоритм x86-64 ядра буквально (частоты в nfreq, устойчивая
сортировка вставкой, слияние двух самых лёгких узлов из очереди листьев и
очереди узлов, глубина символа как длина цепочки parent, сжатие частот вдвое
при дереве глубже предела) — иначе байты сжатого потока разойдутся.

Проверки самой модели (независимые от ядра):
  * равенство Крафта: сумма 2^-len по ненулевым символам равна 1;
  * префиксность: ни один код не является префиксом другого;
  * декодирование: битовый поток, собранный из кодов модели, разбирается
    обратно в исходный список символов.

Кроме .inc для GNU as генерируется nasm-вариант того же набора данных — его
включает драйвер дифференциала tools/x86diff.asm.
"""
import argparse
import pathlib

CLC_ORDER = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]
MAXBITS = 15


# --- модель huff_lengths --------------------------------------------------

def huff_lengths_model(freqs, limit):
    """Длины кодов по частотам: буквальный повтор huff_lengths x86-64 ядра."""
    n = len(freqs)
    if n > 320:
        raise SystemExit("алфавит %d больше order[320]" % n)
    nfreq = [0] * 1024
    for index in range(n):
        nfreq[index] = freqs[index] & 0xFFFFFFFF
    nonzero = sum(1 for index in range(n) if nfreq[index])
    # нулевые частоты поднимаются до 1, пока ненулевых не станет два
    while nonzero < 2:
        for index in range(n):
            if nfreq[index] == 0:
                nfreq[index] = 1
                nonzero += 1
                break
        else:
            raise SystemExit("алфавит меньше двух символов")

    for _round in range(200):
        order = [index for index in range(n) if nfreq[index]]
        n_syms = len(order)
        # устойчивая сортировка вставкой по возрастанию частоты
        for outer in range(1, n_syms):
            key = order[outer]
            inner = outer
            while inner > 0 and nfreq[order[inner - 1]] > nfreq[key]:
                order[inner] = order[inner - 1]
                inner -= 1
            order[inner] = key
        parent = [-1] * 1024
        node_base = n
        nmade = 0
        mia = 0
        mib = 0
        need = n_syms - 1

        def pick_min():
            nonlocal mia, mib
            if mia < n_syms:
                leaf_freq = nfreq[order[mia]]
            else:
                leaf_freq = 0xFFFFFFFF
            if mib < nmade:
                node_freq = nfreq[node_base + mib]
            else:
                node_freq = 0xFFFFFFFF
            if leaf_freq > node_freq:
                node = node_base + mib
                mib += 1
                return node
            leaf = order[mia]
            mia += 1
            return leaf

        while need > 0:
            left = pick_min()
            right = pick_min()
            node = node_base + nmade
            nfreq[node] = (nfreq[left] + nfreq[right]) & 0xFFFFFFFF
            parent[left] = node
            parent[right] = node
            nmade += 1
            need -= 1

        lens = [0] * n
        for index in range(n):
            if nfreq[index] == 0:
                continue
            depth = 0
            current = index
            while parent[current] != -1:
                depth += 1
                current = parent[current]
            lens[index] = depth
        maxd = max(lens) if lens else 0
        if maxd <= limit:
            return lens
        # дерево глубже предела: частоты сжимаются вдвое и строится заново
        for index in range(n):
            if nfreq[index] > 1:
                nfreq[index] >>= 1
    raise SystemExit("сжатие частот не сошлось: предел %d недостижим" % limit)


# --- модель huff_codes ----------------------------------------------------

def huff_codes_model(lens):
    """Канонические коды: счётчики длин, next_code, раздача по порядку."""
    bl_count = [0] * 40
    for length in lens:
        if length:
            bl_count[length] += 1
    next_code = [0] * 40
    code = 0
    for length in range(1, 32):
        code = ((code + bl_count[length - 1]) << 1) & 0xFFFFFFFF
        next_code[length] = code
    codes = []
    for length in lens:
        if length:
            codes.append(next_code[length])
            next_code[length] += 1
        else:
            codes.append(0)
    return codes


def check_model(lens, codes):
    """Независимые свойства таблицы: Крафт, префиксность, декодирование."""
    used = [(code, length) for code, length in zip(codes, lens) if length]
    if not used:
        return
    total = 0
    for _code, length in used:
        total += 1 << (32 - length)
    if total != 1 << 32:
        raise SystemExit("равенство Крафта не выполняется: %d вместо 2^32" % total)
    for index, (code, length) in enumerate(used):
        for other_index, (other_code, other_length) in enumerate(used):
            if index == other_index:
                continue
            if other_length > length:
                if (other_code >> (other_length - length)) == code:
                    raise SystemExit("код не префиксный: %d/%d" % (code, length))
    lengths_by_value = {(code, length): True for code, length in used}
    if len(lengths_by_value) != len(used):
        raise SystemExit("коды не уникальны")


def pack_bits(pairs):
    """Упаковка (код, длина) в байты, старший бит первым — как deflate."""
    acc = 0
    nbits = 0
    out = bytearray()
    for code, length in pairs:
        acc = (acc << length) | code
        nbits += length
        while nbits >= 8:
            nbits -= 8
            out.append((acc >> nbits) & 0xFF)
    if nbits:
        out.append((acc << (8 - nbits)) & 0xFF)
    return bytes(out)


def unpack_bits(data, symbols, lens, codes):
    """Обратный разбор: подтверждает, что таблица реально декодирует поток."""
    lookup = {}
    for symbol, (code, length) in enumerate(zip(codes, lens)):
        if length:
            lookup[(code, length)] = symbol
    out = []
    acc = 0
    length = 0
    total = len(data) * 8
    pos = 0
    while len(out) < len(symbols):
        if pos >= total:
            raise SystemExit("поток кончился раньше символов")
        bit = (data[pos >> 3] >> (7 - (pos & 7))) & 1
        pos += 1
        acc = (acc << 1) | bit
        length += 1
        if length > MAXBITS:
            raise SystemExit("код длиннее предела при разборе")
        symbol = lookup.get((acc, length))
        if symbol is not None:
            out.append(symbol)
            acc = 0
            length = 0
    if out != list(symbols):
        raise SystemExit("разбор потока не совпал с символами")
    return out


# --- наборы частот --------------------------------------------------------

def freq_fixed_deflate():
    """Распределение частот фиксированного блока zlib: длины 8/9/7/8."""
    freqs = [0] * 288
    for index in range(288):
        if index <= 143:
            target = 8
        elif index <= 255:
            target = 9
        elif index <= 279:
            target = 7
        else:
            target = 8
        freqs[index] = 1 << (MAXBITS - target)
    return freqs


def freq_corpus(alphabet):
    """Реалистичные частоты: буквы текста + редкие символы."""
    text = b"".join(b"commit %d: delta corpus line %d payload\n" % (i, i)
                    for i in range(1, 33))
    counts = [0] * alphabet
    for byte in text:
        counts[byte % alphabet] += 1
    for index in range(alphabet):
        if counts[index] == 0:
            counts[index] = 1
    return counts


def freq_fibonacci(count):
    fib = [1, 1]
    while len(fib) < count:
        fib.append(fib[-1] + fib[-2])
    return fib[:count]


def build_cases():
    cases = []
    cases.append(("empty_code", [0] * 286, MAXBITS))
    single = [0] * 286
    single[0] = 5
    cases.append(("single_symbol", single, MAXBITS))
    two = [0] * 286
    two[0] = 1
    two[255] = 1
    cases.append(("two_symbols", two, MAXBITS))
    cases.append(("powers16", [1 << index for index in range(16)], MAXBITS))
    cases.append(("fib17", freq_fibonacci(17), MAXBITS))
    cases.append(("fixed288", freq_fixed_deflate(), MAXBITS))
    cases.append(("ones256", [1] * 256, MAXBITS))
    cases.append(("corpus286", freq_corpus(286), MAXBITS))
    cases.append(("limit7", freq_corpus(19), 7))
    cases.append(("tiny4", [1, 1, 1, 0], MAXBITS))
    cases.append(("overflow32", [0xFFFFFFFF, 0xFFFFFFFE, 0xFFFFFFFF, 1, 0xFFFF0000],
                  MAXBITS))
    cases.append(("skew19", [9, 8, 7, 6, 5, 4, 3, 2, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1],
                  MAXBITS))
    return cases


def build_vectors():
    vectors = []
    for name, freqs, limit in build_cases():
        lens = huff_lengths_model(freqs, limit)
        codes = huff_codes_model(lens)
        check_model(lens, codes)
        symbols = [index for index, length in enumerate(lens) if length][:48]
        if not symbols:
            raise SystemExit("%s: нет символов с длиной" % name)
        pairs = [(codes[symbol], lens[symbol]) for symbol in symbols]
        bits = pack_bits(pairs)
        unpack_bits(bits, symbols, lens, codes)
        maxd = max(lens)
        vectors.append({
            "name": name,
            "freqs": freqs,
            "limit": limit,
            "lens": lens,
            "codes": codes,
            "symbols": symbols,
            "bits": bits,
            "maxd": maxd,
        })
        print("%-14s n=%3d предел=%2d maxd=%2d символов=%2d поток=%d байт"
              % (name, len(freqs), limit, maxd, len(symbols), len(bits)))
    return vectors


# --- выгрузка -------------------------------------------------------------

def emit_gas_bytes(lines, label, data):
    lines.append(label + ":")
    if not data:
        lines.append("    .byte 0")
        return
    for offset in range(0, len(data), 16):
        lines.append("    .byte " + ", ".join("0x%02X" % byte for byte in data[offset:offset + 16]))


def emit_gas_words(lines, label, words):
    lines.append(label + ":")
    if not words:
        lines.append("    .word 0")
        return
    for offset in range(0, len(words), 8):
        lines.append("    .word " + ", ".join("0x%08X" % word for word in words[offset:offset + 8]))


def emit_nasm_bytes(lines, label, data):
    lines.append(label + ":")
    if not data:
        lines.append("    db 0")
        return
    for offset in range(0, len(data), 16):
        lines.append("    db " + ", ".join("0x%02X" % byte for byte in data[offset:offset + 16]))


def emit_nasm_words(lines, label, words):
    lines.append(label + ":")
    if not words:
        lines.append("    dd 0")
        return
    for offset in range(0, len(words), 8):
        lines.append("    dd " + ", ".join("0x%08X" % word for word in words[offset:offset + 8]))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--out", default="build/vectors_huff.inc")
    parser.add_argument("--out-nasm", default="build/vectors_huff_nasm.inc")
    args = parser.parse_args()

    vectors = build_vectors()

    gas = ["    // СГЕНЕРИРОВАНО tools/vectors_huff.py — не редактировать",
           "    .section .rodata", "    .align 3"]
    nasm = ["; СГЕНЕРИРОВАНО tools/vectors_huff.py — не редактировать",
            "section .rodata align=8"]
    for index, vector in enumerate(vectors):
        gas.append("    // %s" % vector["name"])
        nasm.append("; %s" % vector["name"])
        emit_gas_words(gas, "huff_freq_%d" % index, vector["freqs"])
        emit_gas_bytes(gas, "huff_lens_%d" % index, vector["lens"])
        emit_gas_words(gas, "huff_codes_%d" % index, vector["codes"])
        emit_gas_words(gas, "huff_msg_%d" % index, vector["symbols"])
        emit_gas_bytes(gas, "huff_bits_%d" % index, vector["bits"])
        emit_nasm_words(nasm, "huff_freq_%d" % index, vector["freqs"])
        emit_nasm_bytes(nasm, "huff_lens_%d" % index, vector["lens"])
        emit_nasm_words(nasm, "huff_codes_%d" % index, vector["codes"])
        emit_nasm_words(nasm, "huff_msg_%d" % index, vector["symbols"])
        emit_nasm_bytes(nasm, "huff_bits_%d" % index, vector["bits"])
    gas.append("    .align 3")
    gas.append("huff_tab:")
    nasm.append("align 8")
    nasm.append("huff_tab:")
    for index, vector in enumerate(vectors):
        gas.append("    .quad huff_freq_%d, %d, %d, huff_lens_%d, huff_codes_%d, "
                   "huff_msg_%d, %d, huff_bits_%d, %d, %d"
                   % (index, len(vector["freqs"]), vector["limit"], index, index,
                      index, len(vector["symbols"]), index, len(vector["bits"]),
                      vector["maxd"]))
        nasm.append("    dq huff_freq_%d, %d, %d, huff_lens_%d, huff_codes_%d, "
                    "huff_msg_%d, %d, huff_bits_%d, %d, %d"
                    % (index, len(vector["freqs"]), vector["limit"], index, index,
                       index, len(vector["symbols"]), index, len(vector["bits"]),
                       vector["maxd"]))
    gas.append("huff_count: .quad %d" % len(vectors))
    nasm.append("huff_count: dq %d" % len(vectors))

    pathlib.Path(args.out).parent.mkdir(parents=True, exist_ok=True)
    pathlib.Path(args.out).write_text("\n".join(gas) + "\n")
    pathlib.Path(args.out_nasm).write_text("\n".join(nasm) + "\n")
    print("huff: %d случаев -> %s, %s" % (len(vectors), args.out, args.out_nasm))


if __name__ == "__main__":
    main()
