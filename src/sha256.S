// SHA-256 (FIPS 180-4) для буфера целиком — порт на AArch64.
//
// Контракт совпадает с x86-64 ядром (docs/CONTRACT.md основной репы):
//   sha256: x0 = данные, x1 = длина в байтах, x2 = буфер вывода на 32 байта.
//   Дайджест пишется в x2, big-endian, как у hashlib.sha256().digest().
//
// Таблицы K[64] и H0 перенесены из x86-64 ядра байт в байт: это первые 32 бита
// дробных частей кубических (K) и квадратных (H0) корней первых простых.
// Внутренняя память модуля — .bss, как в оригинале: стек не нужен, функция
// нереентерабельна в той же мере. lr сохраняется в .bss-слот sha256_ctx.lr.
//
// Регистры: x0-x15 (все вызываемые). Стек не используется, callee-saved
// (x19-x28, fp) не трогаются; lr восстанавливается перед ret.

    .bss
    .balign 8
sha256_h:    .space 32      // состояние 8 слов
sha256_w:    .space 256     // W[0..63]
sha256_blk:  .space 64      // текущий блок 64 байта
    .balign 8
sha256_ctx:                  // состояние драйвера между вызовами сжатия
    .space 40                // ptr, left, out, total, saved lr

    .section .rodata
    .align 4
    .global sha256_k
sha256_k:
    .word 0x428A2F98, 0x71374491, 0xB5C0FBCF, 0xE9B5DBA5
    .word 0x3956C25B, 0x59F111F1, 0x923F82A4, 0xAB1C5ED5
    .word 0xD807AA98, 0x12835B01, 0x243185BE, 0x550C7DC3
    .word 0x72BE5D74, 0x80DEB1FE, 0x9BDC06A7, 0xC19BF174
    .word 0xE49B69C1, 0xEFBE4786, 0x0FC19DC6, 0x240CA1CC
    .word 0x2DE92C6F, 0x4A7484AA, 0x5CB0A9DC, 0x76F988DA
    .word 0x983E5152, 0xA831C66D, 0xB00327C8, 0xBF597FC7
    .word 0xC6E00BF3, 0xD5A79147, 0x06CA6351, 0x14292967
    .word 0x27B70A85, 0x2E1B2138, 0x4D2C6DFC, 0x53380D13
    .word 0x650A7354, 0x766A0ABB, 0x81C2C92E, 0x92722C85
    .word 0xA2BFE8A1, 0xA81A664B, 0xC24B8B70, 0xC76C51A3
    .word 0xD192E819, 0xD6990624, 0xF40E3585, 0x106AA070
    .word 0x19A4C116, 0x1E376C08, 0x2748774C, 0x34B0BCB5
    .word 0x391C0CB3, 0x4ED8AA4A, 0x5B9CCA4F, 0x682E6FF3
    .word 0x748F82EE, 0x78A5636F, 0x84C87814, 0x8CC70208
    .word 0x90BEFFFA, 0xA4506CEB, 0xBEF9A3F7, 0xC67178F2
    .global sha256_iv
sha256_iv:
    .word 0x6A09E667, 0xBB67AE85, 0x3C6EF372, 0xA54FF53A
    .word 0x510E527F, 0x9B05688C, 0x1F83D9AB, 0x5BE0CD19

    .text
    .align 4
    .global sha256
sha256:
    adrp    x3, sha256_ctx
    add     x3, x3, :lo12:sha256_ctx
    str     x0, [x3, #0]             // данные
    str     x1, [x3, #8]             // остаток длины
    str     x2, [x3, #16]            // буфер вывода
    str     x1, [x3, #24]            // полная длина
    str     x30, [x3, #32]           // lr на время работы

    adrp    x4, sha256_iv
    add     x4, x4, :lo12:sha256_iv
    adrp    x5, sha256_h
    add     x5, x5, :lo12:sha256_h
    ldp     w6, w7, [x4]
    stp     w6, w7, [x5]
    ldp     w6, w7, [x4, #8]
    stp     w6, w7, [x5, #8]
    ldp     w6, w7, [x4, #16]
    stp     w6, w7, [x5, #16]
    ldp     w6, w7, [x4, #24]
    stp     w6, w7, [x5, #24]

.Lsha256_full:
    adrp    x3, sha256_ctx
    add     x3, x3, :lo12:sha256_ctx
    ldr     x1, [x3, #8]             // остаток
    cmp     x1, #64
    b.lo    .Lsha256_tail
    ldr     x0, [x3, #0]             // данные
    adrp    x6, sha256_blk
    add     x6, x6, :lo12:sha256_blk
    mov     x10, #8                  // копия блока по 8 байт: адрес данных
.Lsha256_copy64:
    ldr     x7, [x0], #8
    str     x7, [x6], #8
    subs    x10, x10, #1
    b.ne    .Lsha256_copy64
    sub     x1, x1, #64
    str     x0, [x3, #0]
    str     x1, [x3, #8]
    bl      sha256_compress
    b       .Lsha256_full

.Lsha256_tail:
    // x1 = остаток (< 64), x3 = sha256_ctx
    adrp    x6, sha256_blk
    add     x6, x6, :lo12:sha256_blk
    stp     xzr, xzr, [x6]           // обнулить блок 64 байта
    stp     xzr, xzr, [x6, #16]
    stp     xzr, xzr, [x6, #32]
    stp     xzr, xzr, [x6, #48]
    ldr     x0, [x3, #0]
    mov     x7, #0
.Lsha256_copy_tail:
    cmp     x7, x1
    b.hs    .Lsha256_tail_done
    ldrb    w8, [x0, x7]
    strb    w8, [x6, x7]
    add     x7, x7, #1
    b       .Lsha256_copy_tail
.Lsha256_tail_done:
    mov     w8, #0x80
    strb    w8, [x6, x1]             // бит 1 после данных
    cmp     x1, #56
    b.lo    .Lsha256_with_len
    bl      sha256_compress          // остаток не влез: второй блок
    adrp    x6, sha256_blk
    add     x6, x6, :lo12:sha256_blk
    stp     xzr, xzr, [x6]
    stp     xzr, xzr, [x6, #16]
    stp     xzr, xzr, [x6, #32]
    stp     xzr, xzr, [x6, #48]
.Lsha256_with_len:
    adrp    x3, sha256_ctx
    add     x3, x3, :lo12:sha256_ctx
    ldr     x7, [x3, #24]
    lsl     x7, x7, #3               // полная длина в битах
    rev     x7, x7
    str     x7, [x6, #56]
    bl      sha256_compress

    adrp    x3, sha256_ctx
    add     x3, x3, :lo12:sha256_ctx
    ldr     x2, [x3, #16]            // буфер вывода
    adrp    x4, sha256_h
    add     x4, x4, :lo12:sha256_h
    mov     x5, #0
.Lsha256_store:
    cmp     x5, #32
    b.hs    .Lsha256_ret
    ldr     w6, [x4, x5]
    rev     w6, w6
    str     w6, [x2, x5]
    add     x5, x5, #4
    b       .Lsha256_store
.Lsha256_ret:
    ldr     x30, [x3, #32]
    ret
    .global sha256_end
sha256_end:

// Сжатие одного блока sha256_blk в состояние sha256_h (внутренняя функция).
// Регистры: x0-x14 (вызываемые), callee-saved не трогаются.
sha256_compress:
    adrp    x2, sha256_blk
    add     x2, x2, :lo12:sha256_blk
    adrp    x0, sha256_w
    add     x0, x0, :lo12:sha256_w
    mov     w1, #0
.Lsha256_wload:
    ldr     w3, [x2, x1, lsl #2]
    rev     w3, w3                   // big-endian слово блока
    str     w3, [x0, x1, lsl #2]
    add     w1, w1, #1
    cmp     w1, #16
    b.lo    .Lsha256_wload
    add     x1, x0, #64              // &W[16]
    mov     w2, #16
.Lsha256_wext:
    ldr     w3, [x1, #-8]            // W[t-2]
    ror     w4, w3, #17              // sigma1 = ror17 ^ ror19 ^ shr10
    ror     w5, w3, #19
    eor     w4, w4, w5
    lsr     w5, w3, #10
    eor     w4, w4, w5
    ldr     w3, [x1, #-60]           // W[t-15]
    ror     w5, w3, #7               // sigma0 = ror7 ^ ror18 ^ shr3
    ror     w6, w3, #18
    eor     w5, w5, w6
    lsr     w6, w3, #3
    eor     w5, w5, w6
    add     w4, w4, w5
    ldr     w3, [x1, #-28]           // + W[t-7]
    add     w4, w4, w3
    ldr     w3, [x1, #-64]           // + W[t-16]
    add     w4, w4, w3
    str     w4, [x1], #4
    add     w2, w2, #1
    cmp     w2, #64
    b.lo    .Lsha256_wext

    mov     x8, x0                   // &W[0] для раундов
    adrp    x9, sha256_k
    add     x9, x9, :lo12:sha256_k
    adrp    x13, sha256_h
    add     x13, x13, :lo12:sha256_h
    ldp     w0, w1, [x13]            // a, b
    ldp     w2, w3, [x13, #8]        // c, d
    ldp     w4, w5, [x13, #16]       // e, f
    ldp     w6, w7, [x13, #24]       // g, h
    mov     x13, #64                 // счётчик раундов
.Lsha256_round:
    ror     w10, w4, #6              // Sigma1(e) = ror6 ^ ror11 ^ ror25
    ror     w11, w4, #11
    eor     w10, w10, w11
    ror     w11, w4, #25
    eor     w10, w10, w11
    eor     w11, w5, w6              // Ch(e,f,g) = g ^ (e & (f^g))
    and     w11, w11, w4
    eor     w11, w11, w6
    add     w10, w10, w11
    add     w10, w10, w7             // + h
    ldr     w11, [x9], #4            // + K[t]
    add     w10, w10, w11
    ldr     w11, [x8], #4            // + W[t]  => это T1
    add     w10, w10, w11
    ror     w11, w0, #2              // Sigma0(a) = ror2 ^ ror13 ^ ror22
    ror     w12, w0, #13
    eor     w11, w11, w12
    ror     w12, w0, #22
    eor     w11, w11, w12
    orr     w14, w0, w1              // Maj(a,b,c) = (a&b) | (c & (a|b))
    and     w14, w14, w2
    and     w12, w0, w1
    orr     w12, w12, w14
    add     w11, w11, w12            // => это T2
    mov     w7, w6                   // h = g
    mov     w6, w5                   // g = f
    mov     w5, w4                   // f = e
    add     w4, w3, w10              // e = d + T1
    mov     w3, w2                   // d = c
    mov     w2, w1                   // c = b
    mov     w1, w0                   // b = a
    add     w0, w10, w11             // a = T1 + T2
    subs    x13, x13, #1
    b.ne    .Lsha256_round

    adrp    x15, sha256_h            // x1 занят состоянием b: указатель в x15
    add     x15, x15, :lo12:sha256_h
    ldr     w10, [x15, #0]           // h0 += a
    add     w10, w10, w0
    str     w10, [x15, #0]
    ldr     w10, [x15, #4]
    add     w10, w10, w1
    str     w10, [x15, #4]
    ldr     w10, [x15, #8]
    add     w10, w10, w2
    str     w10, [x15, #8]
    ldr     w10, [x15, #12]
    add     w10, w10, w3
    str     w10, [x15, #12]
    ldr     w10, [x15, #16]
    add     w10, w10, w4
    str     w10, [x15, #16]
    ldr     w10, [x15, #20]
    add     w10, w10, w5
    str     w10, [x15, #20]
    ldr     w10, [x15, #24]
    add     w10, w10, w6
    str     w10, [x15, #24]
    ldr     w10, [x15, #28]
    add     w10, w10, w7
    str     w10, [x15, #28]
    ret

    .section .note.GNU-stack,"",%progbits
