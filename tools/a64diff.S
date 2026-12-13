// Дифференциальный драйвер AArch64: те же случаи и тот же порядок вывода, что
// в tools/x86diff.asm (драйвер x86-64 ядра основного проекта). Потоки
// сравниваются байт в байт целью make diff-x86. Без libc: write/exit.
//
// Раскладка вывода (как в x86diff.asm):
//   adler32: пусто, len1, 5551, 5552, 5553, 11104, цепочка с 5552, 'a'*1000;
//   crc32:   внутреннее состояние на 11104, финальное, пустой диапазон;
//   sha1:    "", "abc", 'a'*55, 'a'*56, FIPS-56, 'a'*1000;
//   sha256:  то же;
//   b64:     QQ==, QUI=, QUJD, QQ@=, QUJ, QQ==QUJD (число байт или -1).
//
// Драйвер держит состояние в x19/x20 — callee-saved, ядро их не трогает
// (это же проверяют обычные харнессы).

    .include "tests/harness_util.inc"

    .text
    .global _start
_start:
    // buf_a: byte[i] = (i*37+11) & 0xFF — тот же генератор, что на x86-64
    adrp    x6, buf_a
    add     x6, x6, :lo12:buf_a
    mov     x7, #0
    mov     w9, #11104
.La_fill:
    mov     w8, w7
    mov     w10, #37
    mul     w8, w8, w10
    add     w8, w8, #11
    strb    w8, [x6, x7]
    add     x7, x7, #1
    cmp     x7, x9
    b.lo    .La_fill
    // buf_b: 'a' * 1000
    adrp    x6, buf_b
    add     x6, x6, :lo12:buf_b
    mov     x7, #0
    mov     w9, #1000
    mov     w10, #0x61
.Lb_fill:
    strb    w10, [x6, x7]
    add     x7, x7, #1
    cmp     x7, x9
    b.lo    .Lb_fill
    adrp    x19, buf_out             // курсор вывода
    add     x19, x19, :lo12:buf_out

    // --- adler32 ---
    mov     w0, #1                  // пустой диапазон
    adrp    x1, buf_a
    add     x1, x1, :lo12:buf_a
    mov     x2, #0
    mov     x3, #0
    bl      adler32_update
    str     w0, [x19], #4
    mov     w0, #1                  // len1
    adrp    x1, buf_a
    add     x1, x1, :lo12:buf_a
    mov     x2, #0
    mov     x3, #1
    bl      adler32_update
    str     w0, [x19], #4
    mov     w0, #1                  // 5551
    adrp    x1, buf_a
    add     x1, x1, :lo12:buf_a
    mov     x2, #0
    mov     w3, #5551
    bl      adler32_update
    str     w0, [x19], #4
    mov     w0, #1                  // 5552 (граница NMAX) — результат нужен для цепочки
    adrp    x1, buf_a
    add     x1, x1, :lo12:buf_a
    mov     x2, #0
    mov     w3, #5552
    bl      adler32_update
    str     w0, [x19], #4
    mov     w0, #1                  // 5553
    adrp    x1, buf_a
    add     x1, x1, :lo12:buf_a
    mov     x2, #0
    mov     w3, #5553
    bl      adler32_update
    str     w0, [x19], #4
    mov     w0, #1                  // 11104 (два блока)
    adrp    x1, buf_a
    add     x1, x1, :lo12:buf_a
    mov     x2, #0
    mov     w3, #11104
    bl      adler32_update
    str     w0, [x19], #4
    mov     w20, w0                 // результат на 11104 — для цепочки
    mov     w0, w20                 // цепочка: продолжение с 5552
    adrp    x1, buf_a
    add     x1, x1, :lo12:buf_a
    mov     w2, #5552
    mov     w3, #11104
    bl      adler32_update
    str     w0, [x19], #4
    mov     w0, #1                  // 'a' * 1000
    adrp    x1, buf_b
    add     x1, x1, :lo12:buf_b
    mov     x2, #0
    mov     w3, #1000
    bl      adler32_update
    str     w0, [x19], #4

    // --- crc32 ---
    mov     w0, #-1                 // внутреннее состояние, 11104 байта
    adrp    x1, buf_a
    add     x1, x1, :lo12:buf_a
    mov     x2, #0
    mov     w3, #11104
    bl      crc32_update
    str     w0, [x19], #4
    bl      crc32_finish
    str     w0, [x19], #4
    mov     w0, #-1                 // пустой диапазон
    adrp    x1, buf_a
    add     x1, x1, :lo12:buf_a
    mov     x2, #0
    mov     x3, #0
    bl      crc32_update
    str     w0, [x19], #4

    // --- sha1 ---
    adrp    x0, buf_a
    add     x0, x0, :lo12:buf_a
    mov     x1, #0
    mov     x2, x19
    bl      sha1
    add     x19, x19, #20
    adrp    x0, str_abc
    add     x0, x0, :lo12:str_abc
    mov     x1, #3
    mov     x2, x19
    bl      sha1
    add     x19, x19, #20
    adrp    x0, buf_b
    add     x0, x0, :lo12:buf_b
    mov     x1, #55
    mov     x2, x19
    bl      sha1
    add     x19, x19, #20
    adrp    x0, buf_b
    add     x0, x0, :lo12:buf_b
    mov     x1, #56
    mov     x2, x19
    bl      sha1
    add     x19, x19, #20
    adrp    x0, fips
    add     x0, x0, :lo12:fips
    mov     x1, #56
    mov     x2, x19
    bl      sha1
    add     x19, x19, #20
    adrp    x0, buf_b
    add     x0, x0, :lo12:buf_b
    mov     w1, #1000
    mov     x2, x19
    bl      sha1
    add     x19, x19, #20

    // --- sha256 ---
    adrp    x0, buf_a
    add     x0, x0, :lo12:buf_a
    mov     x1, #0
    mov     x2, x19
    bl      sha256
    add     x19, x19, #32
    adrp    x0, str_abc
    add     x0, x0, :lo12:str_abc
    mov     x1, #3
    mov     x2, x19
    bl      sha256
    add     x19, x19, #32
    adrp    x0, buf_b
    add     x0, x0, :lo12:buf_b
    mov     x1, #55
    mov     x2, x19
    bl      sha256
    add     x19, x19, #32
    adrp    x0, buf_b
    add     x0, x0, :lo12:buf_b
    mov     x1, #56
    mov     x2, x19
    bl      sha256
    add     x19, x19, #32
    adrp    x0, buf_b
    add     x0, x0, :lo12:buf_b
    mov     w1, #1000
    mov     x2, x19
    bl      sha256
    add     x19, x19, #32

    // --- b64_decode ---
    adrp    x0, b64_1
    add     x0, x0, :lo12:b64_1
    mov     x1, #4
    bl      .Lb64
    adrp    x0, b64_2
    add     x0, x0, :lo12:b64_2
    mov     x1, #4
    bl      .Lb64
    adrp    x0, b64_3
    add     x0, x0, :lo12:b64_3
    mov     x1, #4
    bl      .Lb64
    adrp    x0, b64_4
    add     x0, x0, :lo12:b64_4
    mov     x1, #4
    bl      .Lb64
    adrp    x0, b64_5
    add     x0, x0, :lo12:b64_5
    mov     x1, #3
    bl      .Lb64
    adrp    x0, b64_6
    add     x0, x0, :lo12:b64_6
    mov     x1, #8
    bl      .Lb64

    // ===== дельта и OFS-расстояние =====
    // Раскладка вывода (та же в tools/x86diff.asm): на каждый случай поток
    //   ofs/varint: 8 байт — длина, затем буфер (8 байт для ofs/varint);
    //   insert/copy/emit/flush/create: 8 байт — длина, затем столько байт;
    //   match/hash: 8 байт результат;
    //   apply: 8 байт код, при коде >= 0 — столько же байт;
    //   varint_at: флаг, значение, курсор — по 8 байт;
    //   huff: 8 байт максимальной длины, n байт длин, по 4 байта кодов для
    //         символов с ненулевой длиной.

    adrp    x20, ofs_tab
    add     x20, x20, :lo12:ofs_tab
    adrp    x21, ofs_count
    add     x21, x21, :lo12:ofs_count
    ldr     x21, [x21]
    adrp    x24, buf_tmp
    add     x24, x24, :lo12:buf_tmp
    mov     x22, #0
.Ld_ofs:
    cmp     x22, x21
    b.hs    .Ld_ofs_done
    mov     x9, #24
    mul     x23, x22, x9
    add     x23, x20, x23
    str     xzr, [x24]
    ldr     x0, [x23, #0]
    mov     x1, x24
    bl      ofs_delta_distance
    str     x0, [x19], #8
    ldr     x9, [x24]
    str     x9, [x19], #8
    add     x22, x22, #1
    b       .Ld_ofs
.Ld_ofs_done:

    adrp    x20, varint_tab
    add     x20, x20, :lo12:varint_tab
    adrp    x21, varint_count
    add     x21, x21, :lo12:varint_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_varint:
    cmp     x22, x21
    b.hs    .Ld_varint_done
    mov     x9, #24
    mul     x23, x22, x9
    add     x23, x20, x23
    str     xzr, [x24]
    ldr     w0, [x23, #0]
    mov     x1, x24
    bl      delta_varint
    str     x0, [x19], #8
    ldr     x9, [x24]
    str     x9, [x19], #8
    add     x22, x22, #1
    b       .Ld_varint
.Ld_varint_done:

    adrp    x20, insert_tab
    add     x20, x20, :lo12:insert_tab
    adrp    x21, insert_count
    add     x21, x21, :lo12:insert_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_insert:
    cmp     x22, x21
    b.hs    .Ld_insert_done
    lsl     x23, x22, #5
    add     x23, x20, x23
    ldr     x1, [x23, #0]
    ldr     w0, [x23, #8]
    mov     x2, x24
    bl      delta_insert_instr
    str     x0, [x19], #8
    mov     x1, x0
    mov     x0, x24
    bl      .Lcopy_out
    add     x22, x22, #1
    b       .Ld_insert
.Ld_insert_done:

    adrp    x20, copy_tab
    add     x20, x20, :lo12:copy_tab
    adrp    x21, copy_count
    add     x21, x21, :lo12:copy_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_copy:
    cmp     x22, x21
    b.hs    .Ld_copy_done
    lsl     x23, x22, #5
    add     x23, x20, x23
    ldr     w0, [x23, #0]
    ldr     w1, [x23, #8]
    mov     x2, x24
    bl      delta_copy_instr
    str     x0, [x19], #8
    mov     x1, x0
    mov     x0, x24
    bl      .Lcopy_out
    add     x22, x22, #1
    b       .Ld_copy
.Ld_copy_done:

    adrp    x20, emit_tab
    add     x20, x20, :lo12:emit_tab
    adrp    x21, emit_count
    add     x21, x21, :lo12:emit_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_emit:
    cmp     x22, x21
    b.hs    .Ld_emit_done
    lsl     x23, x22, #5
    add     x23, x20, x23
    ldr     w0, [x23, #0]
    ldr     w1, [x23, #8]
    mov     x2, x24
    bl      delta_emit_copies
    str     x0, [x19], #8
    mov     x1, x0
    mov     x0, x24
    bl      .Lcopy_out
    add     x22, x22, #1
    b       .Ld_emit
.Ld_emit_done:

    adrp    x20, flush_tab
    add     x20, x20, :lo12:flush_tab
    adrp    x21, flush_count
    add     x21, x21, :lo12:flush_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_flush:
    cmp     x22, x21
    b.hs    .Ld_flush_done
    lsl     x23, x22, #5
    add     x23, x20, x23
    ldr     x0, [x23, #0]
    ldr     w1, [x23, #8]
    mov     x2, x24
    bl      delta_flush_literals
    str     x0, [x19], #8
    mov     x1, x0
    mov     x0, x24
    bl      .Lcopy_out
    add     x22, x22, #1
    b       .Ld_flush
.Ld_flush_done:

    adrp    x20, match_tab
    add     x20, x20, :lo12:match_tab
    adrp    x21, match_count
    add     x21, x21, :lo12:match_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_match:
    cmp     x22, x21
    b.hs    .Ld_match_done
    lsl     x23, x22, #5
    add     x23, x20, x23
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    ldr     w2, [x23, #16]
    bl      delta_match_len
    str     x0, [x19], #8
    add     x22, x22, #1
    b       .Ld_match
.Ld_match_done:

    adrp    x20, hash_tab
    add     x20, x20, :lo12:hash_tab
    adrp    x21, hash_count
    add     x21, x21, :lo12:hash_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_hash:
    cmp     x22, x21
    b.hs    .Ld_hash_done
    lsl     x23, x22, #4
    add     x23, x20, x23
    ldr     w0, [x23, #0]
    bl      delta_hash4
    mov     w0, w0
    str     x0, [x19], #8
    add     x22, x22, #1
    b       .Ld_hash
.Ld_hash_done:

    adrp    x20, create_tab
    add     x20, x20, :lo12:create_tab
    adrp    x21, create_count
    add     x21, x21, :lo12:create_count
    ldr     x21, [x21]
    adrp    x25, big_base
    add     x25, x25, :lo12:big_base
    adrp    x26, big_tgt
    add     x26, x26, :lo12:big_tgt
    mov     x22, #0
.Ld_create:
    cmp     x22, x21
    b.hs    .Ld_create_done
    mov     x9, #56
    mul     x23, x22, x9
    add     x23, x20, x23
    ldr     x9, [x23, #48]
    cbz     x9, .Ld_create_stored
    ldr     x0, [x23, #8]
    mov     x1, x25
    bl      .Lfill
    ldr     x0, [x23, #24]
    mov     x1, x26
    bl      .Lfill
    mov     x0, x25
    ldr     x1, [x23, #8]
    mov     x2, x26
    ldr     x3, [x23, #24]
    b       .Ld_create_call
.Ld_create_stored:
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    ldr     x2, [x23, #16]
    ldr     x3, [x23, #24]
.Ld_create_call:
    mov     x4, x24
    bl      delta_create
    str     x0, [x19], #8
    mov     x1, x0
    mov     x0, x24
    bl      .Lcopy_out
    add     x22, x22, #1
    b       .Ld_create
.Ld_create_done:

    adrp    x20, apply_tab
    add     x20, x20, :lo12:apply_tab
    adrp    x21, apply_count
    add     x21, x21, :lo12:apply_count
    ldr     x21, [x21]
    adrp    x25, apply_buf
    add     x25, x25, :lo12:apply_buf
    mov     x22, #0
.Ld_apply:
    cmp     x22, x21
    b.hs    .Ld_apply_done
    lsl     x23, x22, #6
    add     x23, x20, x23
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    ldr     x2, [x23, #16]
    ldr     x3, [x23, #24]
    mov     x4, x25
    ldr     x5, [x23, #32]
    bl      delta_apply
    str     x0, [x19], #8
    cmp     x0, #0
    b.lt    .Ld_apply_next
    mov     x1, x0
    mov     x0, x25
    bl      .Lcopy_out
.Ld_apply_next:
    add     x22, x22, #1
    b       .Ld_apply
.Ld_apply_done:

    adrp    x20, at_tab
    add     x20, x20, :lo12:at_tab
    adrp    x21, at_count
    add     x21, x21, :lo12:at_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_at:
    cmp     x22, x21
    b.hs    .Ld_at_done
    mov     x9, #48
    mul     x23, x22, x9
    add     x23, x20, x23
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    ldr     x2, [x23, #16]
    bl      delta_varint_at
    str     x0, [x19], #8
    str     x1, [x19], #8
    str     x2, [x19], #8
    add     x22, x22, #1
    b       .Ld_at
.Ld_at_done:

    // ===== Хаффман: длины и канонические коды =====
    adrp    x20, huff_tab
    add     x20, x20, :lo12:huff_tab
    adrp    x21, huff_count
    add     x21, x21, :lo12:huff_count
    ldr     x21, [x21]
    adrp    x26, lens_buf
    add     x26, x26, :lo12:lens_buf
    adrp    x27, codes_buf
    add     x27, x27, :lo12:codes_buf
    adrp    x28, blcount_buf
    add     x28, x28, :lo12:blcount_buf
    mov     x22, #0
.Ld_huff:
    cmp     x22, x21
    b.hs    .Ld_huff_done
    mov     x9, #80
    mul     x23, x22, x9
    add     x23, x20, x23
    ldr     x0, [x23, #0]
    ldr     w1, [x23, #8]
    ldr     w2, [x23, #16]
    mov     x3, x26
    bl      huff_lengths
    str     x0, [x19], #8
    mov     x0, x26
    ldr     w1, [x23, #8]
    mov     x2, x27
    mov     x3, x28
    bl      huff_codes
    // длины символов
    mov     x1, x26
    ldr     x25, [x23, #8]
    mov     x0, x1
    mov     x1, x25
    bl      .Lcopy_out
    // коды символов с ненулевой длиной
    mov     x9, #0
.Ld_huff_codes:
    cmp     x9, x25
    b.hs    .Ld_huff_next
    ldrb    w10, [x26, x9]
    cbz     w10, .Ld_huff_cskip
    ldr     w10, [x27, x9, lsl #2]
    str     w10, [x19], #4
.Ld_huff_cskip:
    add     x9, x9, #1
    b       .Ld_huff_codes
.Ld_huff_next:
    add     x22, x22, #1
    b       .Ld_huff
.Ld_huff_done:

    // ===== deflate: сжатие на одних и тех же входах =====
    // Раскладка совпадает с tools/x86diff.asm: на каждый вход четыре прогона
    // (фиксированный блок, динамический, предел из таблицы, малый предел),
    // каждый пишет 8-байтную длину и следом байты потока.
    adrp    x20, defl_tab
    add     x20, x20, :lo12:defl_tab
    adrp    x21, defl_count
    add     x21, x21, :lo12:defl_count
    ldr     x21, [x21]
    adrp    x25, defl_buf
    add     x25, x25, :lo12:defl_buf
    mov     x22, #0
.Ld_defl:
    cmp     x22, x21
    b.hs    .Ld_defl_done
    mov     x9, #96
    mul     x23, x22, x9
    add     x23, x20, x23
    ldr     x0, [x23, #0]            // фиксированный блок
    ldr     x1, [x23, #8]
    mov     x2, x25
    bl      deflate_fixed
    str     x0, [x19], #8
    mov     x1, x0
    mov     x0, x25
    bl      .Lcopy_out
    ldr     x0, [x23, #0]            // динамический блок
    ldr     x1, [x23, #8]
    mov     x2, x25
    bl      deflate_dyn
    str     x0, [x19], #8
    mov     x1, x0
    mov     x0, x25
    bl      .Lcopy_out
    ldr     x0, [x23, #0]            // несколько блоков по пределу
    ldr     x1, [x23, #8]
    mov     x2, x25
    ldr     w3, [x23, #64]
    bl      deflate_dyn_lim
    str     x0, [x19], #8
    mov     x1, x0
    mov     x0, x25
    bl      .Lcopy_out
    ldr     x0, [x23, #0]            // и по сотне байт
    ldr     x1, [x23, #8]
    mov     x2, x25
    ldr     w3, [x23, #88]
    bl      deflate_dyn_lim
    str     x0, [x19], #8
    mov     x1, x0
    mov     x0, x25
    bl      .Lcopy_out
    add     x22, x22, #1
    b       .Ld_defl
.Ld_defl_done:

    // ===== inflate: разжатие на одних и тех же потоках =====
    // Раскладка совпадает с tools/x86diff.asm: 8 байт кода возврата, 4 байта
    // inf_err, 8 байт числа записанных байт, 8 байт смещения первого байта за
    // zlib-потоком (только при успехе) и сам вывод.
    adrp    x20, inf_tab
    add     x20, x20, :lo12:inf_tab
    adrp    x21, inf_count
    add     x21, x21, :lo12:inf_count
    ldr     x21, [x21]
    adrp    x24, inf_buf
    add     x24, x24, :lo12:inf_buf
    adrp    x28, inf_err
    add     x28, x28, :lo12:inf_err
    mov     x22, #0
.Ld_inf:
    cmp     x22, x21
    b.hs    .Ld_inf_done
    mov     x9, #96
    mul     x23, x22, x9
    add     x23, x20, x23
    ldr     x25, [x23, #0]           // поток
    ldr     x26, [x23, #8]           // его длина
    mov     x0, x25
    mov     x1, x26
    mov     x2, x24
    bl      inflate
    mov     x11, x9                  // первый байт за zlib-потоком
    mov     x27, x0                  // код возврата
    str     x0, [x19], #8
    ldr     w0, [x28]
    str     w0, [x19], #4
    adrp    x9, inf_out
    add     x9, x9, :lo12:inf_out
    ldr     x10, [x9]
    sub     x10, x10, x24            // сколько байт записано
    str     x10, [x19], #8
    cmp     x27, #0
    b.lt    .Ld_inf_pe
    sub     x11, x11, x25            // смещение за потоком (только при успехе)
    b       .Ld_inf_pe_save
.Ld_inf_pe:
    mov     x11, #0
.Ld_inf_pe_save:
    str     x11, [x19], #8
    mov     x0, x24
    mov     x1, x10
    bl      .Lcopy_out
    ldr     w9, [x23, #48]           // вместимость для inflate_lim
    cbz     w9, .Ld_inf_next
    mov     x0, x25
    mov     x1, x26
    mov     x2, x24
    mov     w3, w9
    bl      inflate_lim
    mov     x11, x9
    mov     x27, x0
    str     x0, [x19], #8
    ldr     w0, [x28]
    str     w0, [x19], #4
    adrp    x9, inf_out
    add     x9, x9, :lo12:inf_out
    ldr     x10, [x9]
    sub     x10, x10, x24
    str     x10, [x19], #8
    cmp     x27, #0
    b.lt    .Ld_inf_pe2
    sub     x11, x11, x25
    b       .Ld_inf_pe2_save
.Ld_inf_pe2:
    mov     x11, #0
.Ld_inf_pe2_save:
    str     x11, [x19], #8
    mov     x0, x24
    mov     x1, x10
    bl      .Lcopy_out
.Ld_inf_next:
    add     x22, x22, #1
    b       .Ld_inf
.Ld_inf_done:


    // ===== партия 5: pack, objmodel, refs, idxhash =====
    // Раскладка совпадает с tools/x86diff.asm: на каждый случай 8 байт кода
    // возврата и следом ровно столько байт, сколько функция записала в буфер.
    // Указатели в поток не попадают: только смещения от начала данных.

    adrp    x24, buf_tmp
    add     x24, x24, :lo12:buf_tmp

    // --- pack_header: 8 байт кода и 12 байт заголовка ---
    adrp    x20, pack_hdr_tab
    add     x20, x20, :lo12:pack_hdr_tab
    adrp    x21, pack_hdr_count
    add     x21, x21, :lo12:pack_hdr_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_pkh:
    cmp     x22, x21
    b.hs    .Ld_pkh_done
    mov     x9, #24
    mul     x23, x22, x9
    add     x23, x20, x23
    ldr     w0, [x23, #0]
    mov     x1, x24
    bl      pack_header
    str     x0, [x19], #8
    mov     x0, x24
    mov     x1, #12
    bl      .Lcopy_out
    add     x22, x22, #1
    b       .Ld_pkh
.Ld_pkh_done:

    // --- pack_obj_header: 8 байт кода и ровно столько байт заголовка ---
    adrp    x20, pack_oh_tab
    add     x20, x20, :lo12:pack_oh_tab
    adrp    x21, pack_oh_count
    add     x21, x21, :lo12:pack_oh_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_poh:
    cmp     x22, x21
    b.hs    .Ld_poh_done
    lsl     x23, x22, #5
    add     x23, x20, x23
    ldr     w0, [x23, #0]
    ldr     w1, [x23, #8]
    mov     x2, x24
    bl      pack_obj_header
    str     x0, [x19], #8
    mov     x25, x0
    mov     x0, x24
    mov     x1, x25
    bl      .Lcopy_out
    add     x22, x22, #1
    b       .Ld_poh
.Ld_poh_done:

    // --- pack_entry: 8 байт кода и байты записи ---
    adrp    x20, pack_entry_tab
    add     x20, x20, :lo12:pack_entry_tab
    adrp    x21, pack_entry_count
    add     x21, x21, :lo12:pack_entry_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_pke:
    cmp     x22, x21
    b.hs    .Ld_pke_done
    mov     x9, #48
    mul     x23, x22, x9
    add     x23, x20, x23
    ldr     w0, [x23, #0]
    ldr     w1, [x23, #8]
    ldr     x2, [x23, #16]
    mov     x3, x24
    bl      pack_entry
    str     x0, [x19], #8
    mov     x25, x0
    mov     x0, x24
    mov     x1, x25
    bl      .Lcopy_out
    add     x22, x22, #1
    b       .Ld_pke
.Ld_pke_done:

    // --- pack_entry_delta: 8 байт кода и байты записи ---
    adrp    x20, pack_delta_tab
    add     x20, x20, :lo12:pack_delta_tab
    adrp    x21, pack_delta_count
    add     x21, x21, :lo12:pack_delta_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_pkd:
    cmp     x22, x21
    b.hs    .Ld_pkd_done
    mov     x9, #48
    mul     x23, x22, x9
    add     x23, x20, x23
    ldr     w0, [x23, #0]
    ldr     w1, [x23, #8]
    ldr     x2, [x23, #16]
    mov     x3, x24
    bl      pack_entry_delta
    str     x0, [x19], #8
    mov     x25, x0
    mov     x0, x24
    mov     x1, x25
    bl      .Lcopy_out
    add     x22, x22, #1
    b       .Ld_pkd
.Ld_pkd_done:

    // --- pack_trailer: 8 байт кода и 20 байт SHA-1 ---
    adrp    x20, pack_trailer_tab
    add     x20, x20, :lo12:pack_trailer_tab
    adrp    x21, pack_trailer_count
    add     x21, x21, :lo12:pack_trailer_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_pkt:
    cmp     x22, x21
    b.hs    .Ld_pkt_done
    lsl     x23, x22, #5
    add     x23, x20, x23
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    mov     x2, x24
    bl      pack_trailer
    str     x0, [x19], #8
    mov     x0, x24
    mov     x1, #20
    bl      .Lcopy_out
    add     x22, x22, #1
    b       .Ld_pkt
.Ld_pkt_done:

    // --- obj_parse_header: 8 байт типа и 8 байт смещения тела ---
    adrp    x20, om_parse_tab
    add     x20, x20, :lo12:om_parse_tab
    adrp    x21, om_parse_count
    add     x21, x21, :lo12:om_parse_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_oph:
    cmp     x22, x21
    b.hs    .Ld_oph_done
    lsl     x23, x22, #5
    add     x23, x20, x23
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    bl      obj_parse_header
    str     x0, [x19], #8
    str     x1, [x19], #8
    add     x22, x22, #1
    b       .Ld_oph
.Ld_oph_done:

    // --- obj_header_encode: 8 байт кода и байты заголовка ---
    adrp    x20, om_encode_tab
    add     x20, x20, :lo12:om_encode_tab
    adrp    x21, om_encode_count
    add     x21, x21, :lo12:om_encode_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_ohe:
    cmp     x22, x21
    b.hs    .Ld_ohe_done
    lsl     x23, x22, #5
    add     x23, x20, x23
    ldr     w0, [x23, #0]
    ldr     w1, [x23, #8]
    mov     x2, x24
    bl      obj_header_encode
    str     x0, [x19], #8
    mov     x25, x0
    mov     x0, x24
    mov     x1, x25
    bl      .Lcopy_out
    add     x22, x22, #1
    b       .Ld_ohe
.Ld_ohe_done:

    // --- sha_hex_to_bin: 8 байт кода и 20 байт буфера ---
    adrp    x20, om_h2b_tab
    add     x20, x20, :lo12:om_h2b_tab
    adrp    x21, om_h2b_count
    add     x21, x21, :lo12:om_h2b_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_h2b:
    cmp     x22, x21
    b.hs    .Ld_h2b_done
    mov     x9, #24
    mul     x23, x22, x9
    add     x23, x20, x23
    mov     x9, #20
    mov     x26, #0
.Ld_h2b_zero:
    cmp     x26, x9
    b.hs    .Ld_h2b_zero_done
    strb    wzr, [x24, x26]
    add     x26, x26, #1
    b       .Ld_h2b_zero
.Ld_h2b_zero_done:
    ldr     x0, [x23, #0]
    mov     x1, x24
    bl      sha_hex_to_bin
    str     x0, [x19], #8
    mov     x0, x24
    mov     x1, #20
    bl      .Lcopy_out
    add     x22, x22, #1
    b       .Ld_h2b
.Ld_h2b_done:

    // --- sha_bin_to_hex: 8 байт кода и 40 байт буфера ---
    adrp    x20, om_b2h_tab
    add     x20, x20, :lo12:om_b2h_tab
    adrp    x21, om_b2h_count
    add     x21, x21, :lo12:om_b2h_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_b2h:
    cmp     x22, x21
    b.hs    .Ld_b2h_done
    lsl     x23, x22, #4
    add     x23, x20, x23
    ldr     x0, [x23, #0]
    mov     x1, x24
    bl      sha_bin_to_hex
    str     x0, [x19], #8
    mov     x0, x24
    mov     x1, #40
    bl      .Lcopy_out
    add     x22, x22, #1
    b       .Ld_b2h
.Ld_b2h_done:

    // --- commit_next_sha: флаг, тип и 40 hex, затем курсор-ограничитель ---
    adrp    x20, om_cns_tab
    add     x20, x20, :lo12:om_cns_tab
    adrp    x21, om_cns_count
    add     x21, x21, :lo12:om_cns_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_cns_body:
    cmp     x22, x21
    b.hs    .Ld_cns_done
    mov     x9, #40
    mul     x23, x22, x9
    add     x23, x20, x23
    mov     x27, #0                  // курсор
.Ld_cns_field:
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    mov     x2, x27
    bl      commit_next_sha
    cbz     x0, .Ld_cns_end
    mov     x27, x2
    mov     x26, #1
    str     x26, [x19], #8
    mov     x26, x1
    str     x26, [x19], #8
    mov     x1, #40
    bl      .Lcopy_out
    b       .Ld_cns_field
.Ld_cns_end:
    str     xzr, [x19], #8
    str     x2, [x19], #8
    add     x22, x22, #1
    b       .Ld_cns_body
.Ld_cns_done:

    // --- commit_tree_sha: 8 байт кода и 20 байт буфера ---
    adrp    x20, om_cts_tab
    add     x20, x20, :lo12:om_cts_tab
    adrp    x21, om_cts_count
    add     x21, x21, :lo12:om_cts_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_cts:
    cmp     x22, x21
    b.hs    .Ld_cts_done
    lsl     x23, x22, #5
    add     x23, x20, x23
    mov     x9, #20
    mov     x26, #0
.Ld_cts_zero:
    cmp     x26, x9
    b.hs    .Ld_cts_zero_done
    strb    wzr, [x24, x26]
    add     x26, x26, #1
    b       .Ld_cts_zero
.Ld_cts_zero_done:
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    mov     x2, x24
    bl      commit_tree_sha
    str     x0, [x19], #8
    mov     x0, x24
    mov     x1, #20
    bl      .Lcopy_out
    add     x22, x22, #1
    b       .Ld_cts
.Ld_cts_done:

    // --- ref_name_valid: 8 байт ответа ---
    adrp    x20, rf_nv_tab
    add     x20, x20, :lo12:rf_nv_tab
    adrp    x21, rf_nv_count
    add     x21, x21, :lo12:rf_nv_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_rnv:
    cmp     x22, x21
    b.hs    .Ld_rnv_done
    mov     x9, #24
    mul     x23, x22, x9
    add     x23, x20, x23
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    bl      ref_name_valid
    str     x0, [x19], #8
    add     x22, x22, #1
    b       .Ld_rnv
.Ld_rnv_done:

    // --- ref_parse_loose: 8 байт кода, затем значение (20 байт или имя) ---
    adrp    x20, rf_pl_tab
    add     x20, x20, :lo12:rf_pl_tab
    adrp    x21, rf_pl_count
    add     x21, x21, :lo12:rf_pl_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_rpl:
    cmp     x22, x21
    b.hs    .Ld_rpl_done
    mov     x9, #40
    mul     x23, x22, x9
    add     x23, x20, x23
    mov     x26, #0
    mov     x9, #20
.Ld_rpl_zero:
    cmp     x26, x9
    b.hs    .Ld_rpl_zero_done
    strb    wzr, [x24, x26]
    add     x26, x26, #1
    b       .Ld_rpl_zero
.Ld_rpl_zero_done:
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    mov     x2, x24
    bl      ref_parse_loose
    str     x0, [x19], #8
    cmp     x0, #0
    b.eq    .Ld_rpl_next
    cmp     x0, #1
    b.ne    .Ld_rpl_sym
    mov     x0, x24
    mov     x1, #20
    bl      .Lcopy_out
    b       .Ld_rpl_next
.Ld_rpl_sym:
    mov     x0, x1
    mov     x1, x2
    bl      .Lcopy_out
.Ld_rpl_next:
    add     x22, x22, #1
    b       .Ld_rpl
.Ld_rpl_done:

    // --- ref_short_name: 8 байт флага, смещение и длина компонента ---
    adrp    x20, rf_sn_tab
    add     x20, x20, :lo12:rf_sn_tab
    adrp    x21, rf_sn_count
    add     x21, x21, :lo12:rf_sn_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_rsn:
    cmp     x22, x21
    b.hs    .Ld_rsn_done
    mov     x9, #40
    mul     x23, x22, x9
    add     x23, x20, x23
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    bl      ref_short_name
    cbz     x0, .Ld_rsn_none
    ldr     x9, [x23, #0]
    sub     x0, x0, x9               // смещение компонента от начала имени
    str     x0, [x19], #8
    str     x1, [x19], #8
    b       .Ld_rsn_next
.Ld_rsn_none:
    str     xzr, [x19], #8
    str     xzr, [x19], #8
.Ld_rsn_next:
    add     x22, x22, #1
    b       .Ld_rsn
.Ld_rsn_done:

    // --- refs_next_packed: флаг, смещение hex, смещение имени, длина ---
    adrp    x20, rf_np_tab
    add     x20, x20, :lo12:rf_np_tab
    adrp    x21, rf_np_count
    add     x21, x21, :lo12:rf_np_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_rnp_body:
    cmp     x22, x21
    b.hs    .Ld_rnp_done
    lsl     x23, x22, #5
    add     x23, x20, x23
    ldr     x25, [x23, #0]           // содержимое
    ldr     x26, [x23, #8]           // его длина
    mov     x27, #0                  // курсор
.Ld_rnp_rec:
    mov     x0, x25
    mov     x1, x26
    mov     x2, x27
    bl      refs_next_packed
    cbz     x0, .Ld_rnp_end
    mov     x27, x3
    mov     x9, #1
    str     x9, [x19], #8
    sub     x9, x0, x25              // смещение 40 hex
    str     x9, [x19], #8
    sub     x9, x1, x25              // смещение имени
    str     x9, [x19], #8
    str     x2, [x19], #8
    b       .Ld_rnp_rec
.Ld_rnp_end:
    str     xzr, [x19], #8
    add     x22, x22, #1
    b       .Ld_rnp_body
.Ld_rnp_done:

    // --- refs_find_packed: 8 байт кода, при находке три поля результата ---
    adrp    x20, rf_find_tab
    add     x20, x20, :lo12:rf_find_tab
    adrp    x21, rf_find_count
    add     x21, x21, :lo12:rf_find_count
    ldr     x21, [x21]
    adrp    x25, buf_req
    add     x25, x25, :lo12:buf_req
    adrp    x26, buf_res
    add     x26, x26, :lo12:buf_res
    mov     x22, #0
.Ld_rfp:
    cmp     x22, x21
    b.hs    .Ld_rfp_done
    lsl     x23, x22, #6
    add     x23, x20, x23
    ldr     x9, [x23, #0]
    str     x9, [x25, #0]
    ldr     x9, [x23, #8]
    str     x9, [x25, #8]
    ldr     x9, [x23, #16]
    str     x9, [x25, #16]
    ldr     x9, [x23, #24]
    str     x9, [x25, #24]
    str     x26, [x25, #32]
    mov     x0, x25
    bl      refs_find_packed
    str     x0, [x19], #8
    cmp     x0, #1
    b.ne    .Ld_rfp_next
    ldr     x9, [x23, #0]            // содержимое
    ldr     x10, [x26, #0]
    sub     x10, x10, x9
    str     x10, [x19], #8           // смещение 40 hex
    ldr     x10, [x26, #8]
    sub     x10, x10, x9
    str     x10, [x19], #8           // смещение имени
    ldr     x10, [x26, #16]
    str     x10, [x19], #8           // длина имени
.Ld_rfp_next:
    add     x22, x22, #1
    b       .Ld_rfp
.Ld_rfp_done:

    // --- odb_idx_parse_line: флаг, тип, смещение, размер ---
    adrp    x20, rf_idx_tab
    add     x20, x20, :lo12:rf_idx_tab
    adrp    x21, rf_idx_count
    add     x21, x21, :lo12:rf_idx_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_ixl:
    cmp     x22, x21
    b.hs    .Ld_ixl_done
    mov     x9, #48
    mul     x23, x22, x9
    add     x23, x20, x23
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    add     x1, x0, x1
    bl      odb_idx_parse_line
    cbz     x0, .Ld_ixl_none
    mov     x9, #1
    str     x9, [x19], #8
    str     x1, [x19], #8
    str     x2, [x19], #8
    str     x3, [x19], #8
    b       .Ld_ixl_next
.Ld_ixl_none:
    str     xzr, [x19], #8
.Ld_ixl_next:
    add     x22, x22, #1
    b       .Ld_ixl
.Ld_ixl_done:

    // --- idxhash_slot: 8 байт гнезда ---
    adrp    x20, ix_slot_tab
    add     x20, x20, :lo12:ix_slot_tab
    adrp    x21, ix_slot_count
    add     x21, x21, :lo12:ix_slot_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_ihs:
    cmp     x22, x21
    b.hs    .Ld_ihs_done
    mov     x9, #24
    mul     x23, x22, x9
    add     x23, x20, x23
    ldr     x0, [x23, #0]
    bl      idxhash_slot
    str     x0, [x19], #8
    add     x22, x22, #1
    b       .Ld_ihs
.Ld_ihs_done:

    // --- idx_line_end: 8 байт смещения начала следующей строки ---
    adrp    x20, ix_line_tab
    add     x20, x20, :lo12:ix_line_tab
    adrp    x21, ix_line_count
    add     x21, x21, :lo12:ix_line_count
    ldr     x21, [x21]
    mov     x22, #0
.Ld_ile:
    cmp     x22, x21
    b.hs    .Ld_ile_done
    lsl     x23, x22, #5
    add     x23, x20, x23
    ldr     x25, [x23, #0]           // данные
    ldr     x9, [x23, #8]
    add     x1, x25, x9              // конец данных
    ldr     x9, [x23, #16]
    add     x0, x25, x9              // начало строки
    bl      idx_line_end
    sub     x0, x0, x25
    str     x0, [x19], #8
    add     x22, x22, #1
    b       .Ld_ile
.Ld_ile_done:

    // --- сборка таблицы, поиск и чтение: фикстуры .idx ---
    adrp    x20, ix_fix_tab
    add     x20, x20, :lo12:ix_fix_tab
    adrp    x21, ix_fix_count
    add     x21, x21, :lo12:ix_fix_count
    ldr     x21, [x21]
    adrp    x25, buf_table
    add     x25, x25, :lo12:buf_table
    mov     x22, #0
.Ld_ixf:
    cmp     x22, x21
    b.hs    .Ld_ixf_done
    mov     x9, #88
    mul     x23, x22, x9
    add     x23, x20, x23
    adrp    x27, buf_req
    add     x27, x27, :lo12:buf_req
    ldr     x9, [x23, #0]
    str     x9, [x27, #0]
    ldr     x9, [x23, #8]
    str     x9, [x27, #8]
    str     x25, [x27, #16]
    ldr     x9, [x23, #32]
    str     x9, [x27, #24]
    mov     x0, x27
    bl      odb_idx_hash_build
    str     x0, [x19], #8
    // таблица целиком: 2^n записей по 8 байт (смещения или -1)
    mov     x9, #1
    ldr     x10, [x23, #32]
    lsl     x9, x9, x10
    lsl     x9, x9, #3               // столько байт занимает таблица
    mov     x0, x25
    mov     x1, x9
    bl      .Lcopy_out
    ldr     x9, [x23, #40]           // ожидаемый код сборки
    cmp     x9, #0
    b.lt    .Ld_ixf_next

    // поиск по таблице
    ldr     x26, [x23, #56]          // число запросов поиска
    ldr     x24, [x23, #48]          // их таблица
    mov     x28, #0
.Ld_ixf_find:
    cmp     x28, x26
    b.hs    .Ld_ixf_find_done
    mov     x9, #48
    mul     x9, x28, x9
    add     x9, x24, x9
    adrp    x27, buf_req
    add     x27, x27, :lo12:buf_req
    ldr     x10, [x23, #16]
    str     x10, [x27, #0]
    ldr     x10, [x23, #24]
    str     x10, [x27, #8]
    str     x25, [x27, #16]
    ldr     x10, [x23, #32]
    str     x10, [x27, #24]
    ldr     x10, [x9, #0]
    str     x10, [x27, #32]
    mov     x0, x27
    bl      odb_idx_hash_find
    str     x0, [x19], #8
    cmp     x0, #1
    b.ne    .Ld_ixf_find_next
    str     x1, [x19], #8
    str     x2, [x19], #8
    str     x3, [x19], #8
.Ld_ixf_find_next:
    add     x28, x28, #1
    b       .Ld_ixf_find
.Ld_ixf_find_done:

    // чтение объекта через таблицу
    ldr     x26, [x23, #72]          // число запросов чтения
    ldr     x24, [x23, #64]          // их таблица
    mov     x28, #0
.Ld_ixf_get:
    cmp     x28, x26
    b.hs    .Ld_ixf_get_done
    mov     x9, #48
    mul     x9, x28, x9
    add     x9, x24, x9
    adrp    x27, buf_req
    add     x27, x27, :lo12:buf_req
    ldr     x10, [x23, #16]
    str     x10, [x27, #0]
    ldr     x10, [x23, #24]
    str     x10, [x27, #8]
    ldr     x10, [x9, #0]
    str     x10, [x27, #16]
    adrp    x10, dbg_cb_copy
    add     x10, x10, :lo12:dbg_cb_copy
    str     x10, [x27, #24]
    ldr     x10, [x23, #80]
    str     x10, [x27, #32]
    adrp    x10, buf_dup
    add     x10, x10, :lo12:buf_dup
    str     x10, [x27, #40]
    ldr     x10, [x9, #16]
    str     x10, [x27, #48]
    str     x25, [x27, #56]
    ldr     x10, [x23, #32]
    str     x10, [x27, #64]
    mov     x0, x27
    bl      odb_get_hashed
    mov     x9, x0
    str     x0, [x19], #8
    cmp     x9, #0
    b.le    .Ld_ixf_get_next
    adrp    x0, buf_dup
    add     x0, x0, :lo12:buf_dup
    mov     x1, x9
    bl      .Lcopy_out
.Ld_ixf_get_next:
    add     x28, x28, #1
    b       .Ld_ixf_get
.Ld_ixf_get_done:
.Ld_ixf_next:
    add     x22, x22, #1
    b       .Ld_ixf
.Ld_ixf_done:

    // записать поток результатов и выйти
    adrp    x1, buf_out
    add     x1, x1, :lo12:buf_out
    sub     x2, x19, x1              // сколько накопилось
    mov     x0, #1
    mov     x8, #64
    svc     #0
    mov     x0, #0
    bl      hw_exit

// dbg_cb_copy: callback чтения тела для odb_get_hashed.
// x0 = контекст (тело), x1 = смещение, x2 = буфер, x3 = длина → x0 = сколько
// скопировано. Тот же callback в tools/x86diff.asm.
dbg_cb_copy:
    mov     x9, #0
.Lcbc_loop:
    cmp     x9, x3
    b.hs    .Lcbc_done
    add     x10, x1, x9
    ldrb    w11, [x0, x10]
    strb    w11, [x2, x9]
    add     x9, x9, #1
    b       .Lcbc_loop
.Lcbc_done:
    mov     x0, x3
    ret

// .Lb64: разобрать base64 (x0 = вход, x1 = длина), результат — 8 байт в поток.
.Lb64:
    stp     x29, x30, [sp, #-16]!
    adrp    x2, buf_tmp
    add     x2, x2, :lo12:buf_tmp
    bl      b64_decode
    str     x0, [x19], #8
    ldp     x29, x30, [sp], #16
    ret

// .Lcopy_out: x0 = источник, x1 = длина — копирует байты в курсор x19.
// Меняет x0, x1, x9, w10.
.Lcopy_out:
    cbz     x1, .Lco_done
.Lco_loop:
    ldrb    w10, [x0]
    strb    w10, [x19]
    add     x0, x0, #1
    add     x19, x19, #1
    sub     x1, x1, #1
    cbnz    x1, .Lco_loop
.Lco_done:
    ret

// .Lfill: x0 = длина, x1 = буфер -> buf[i] = (i*37+11) & 0xFF (рецепт данных
// для случаев delta_create с базой на пределе; тот же генератор, что в питоне).
// Меняет x4, w5, w6.
.Lfill:
    mov     x4, #0
.Lfill_loop:
    cmp     x4, x0
    b.hs    .Lfill_done
    mov     w5, w4
    mov     w6, #37
    mul     w5, w5, w6
    add     w5, w5, #11
    strb    w5, [x1, x4]
    add     x4, x4, #1
    b       .Lfill_loop
.Lfill_done:
    ret

    .section .rodata
str_abc: .ascii "abc"
fips:    .ascii "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"
b64_1:   .ascii "QQ=="
b64_2:   .ascii "QUI="
b64_3:   .ascii "QUJD"
b64_4:   .ascii "QQ@="
b64_5:   .ascii "QUJ"
b64_6:   .ascii "QQ==QUJD"

    .section .bss
    .balign 8
buf_a:      .space 11104
buf_b:      .space 1000
buf_tmp:    .space 8192             // коды примитивов и дельты (буфер вывода)
buf_out:    .space 4194304          // весь поток результатов
defl_buf:   .space 200000            // вывод дефлейта
inf_buf:    .space 200000            // вывод инфлейта
apply_buf:  .space 70000            // вывод delta_apply (копия 65536)
big_base:   .space 262145           // база на пределе 262144/262145
big_tgt:    .space 4096
lens_buf:   .space 512
codes_buf:  .space 2048
blcount_buf:.space 256
buf_req:    .space 72              // запросы refs_find_packed / idxhash
buf_res:    .space 24              // результат refs_find_packed
buf_table:  .space 2048            // таблица гнёзд (до 2^8 записей по 8 байт)
buf_dup:    .space 1024            // буфер тела для odb_get_hashed

    .section .note.GNU-stack,"",%progbits

    .include "build/vectors_deflate.inc"
    .include "build/vectors_inflate.inc"
    .include "build/vectors_ofsdelta.inc"
    .include "build/vectors_delta.inc"
    .include "build/vectors_huff.inc"
    .include "build/vectors_pack.inc"
    .include "build/vectors_objmodel.inc"
    .include "build/vectors_refs.inc"
    .include "build/vectors_idxhash.inc"