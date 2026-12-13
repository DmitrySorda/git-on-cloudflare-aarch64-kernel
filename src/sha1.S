// SHA-1 (FIPS 180-1) для буфера целиком — порт на AArch64.
//
// Контракт совпадает с x86-64 ядром (docs/CONTRACT.md основной репы):
//   sha1: x0 = данные, x1 = длина в байтах, x2 = буфер вывода на 20 байт.
//   Дайджест пишется в x2, порядок байт — big-endian, как у git.
//
// Внутренняя память модуля — как в x86-64 ядре (.bss), поэтому стек не нужен
// и функция нереентерабельна ровно в той же мере, что и оригинал.
// Календарный регистр lr сохраняется в .bss-слот sha1_ctx.lr на время работы
// (sha1_compress вызывается через bl).
//
// Регистры: x0-x15 (все вызываемые). Стек не используется, callee-saved
// (x19-x28, fp) не трогаются; lr восстанавливается перед ret.

    .bss
    .balign 8
sha1_h:      .space 20      // состояние 5 слов
sha1_w:      .space 320     // W[0..79]
sha1_blk:    .space 64      // текущий блок 64 байта
    .balign 8
sha1_ctx:                    // состояние драйвера между вызовами сжатия
    .space 40                // ptr, left, out, total, saved lr

    .section .rodata
    .align 4
sha1_iv:
    .word 0x67452301, 0xEFCDAB89, 0x98BADCFE, 0x10325476, 0xC3D2E1F0

    .text
    .align 4
    .global sha1
sha1:
    adrp    x3, sha1_ctx
    add     x3, x3, :lo12:sha1_ctx
    str     x0, [x3, #0]             // данные
    str     x1, [x3, #8]             // остаток длины
    str     x2, [x3, #16]            // буфер вывода
    str     x1, [x3, #24]            // полная длина
    str     x30, [x3, #32]           // lr на время работы

    adrp    x4, sha1_iv
    add     x4, x4, :lo12:sha1_iv
    adrp    x5, sha1_h
    add     x5, x5, :lo12:sha1_h
    ldp     w6, w7, [x4]
    stp     w6, w7, [x5]
    ldp     w6, w7, [x4, #8]
    stp     w6, w7, [x5, #8]
    ldr     w6, [x4, #16]
    str     w6, [x5, #16]

.Lsha1_full:
    adrp    x3, sha1_ctx
    add     x3, x3, :lo12:sha1_ctx
    ldr     x1, [x3, #8]             // остаток
    cmp     x1, #64
    b.lo    .Lsha1_tail
    ldr     x0, [x3, #0]             // данные
    adrp    x6, sha1_blk
    add     x6, x6, :lo12:sha1_blk
    mov     x10, #8                  // копия блока по 8 байт: адрес данных
.Lsha1_copy64:
    ldr     x7, [x0], #8
    str     x7, [x6], #8
    subs    x10, x10, #1
    b.ne    .Lsha1_copy64
    sub     x1, x1, #64
    str     x0, [x3, #0]
    str     x1, [x3, #8]
    bl      sha1_compress
    b       .Lsha1_full

.Lsha1_tail:
    // x1 = остаток (< 64), x3 = sha1_ctx
    adrp    x6, sha1_blk
    add     x6, x6, :lo12:sha1_blk
    stp     xzr, xzr, [x6]           // обнулить блок 64 байта
    stp     xzr, xzr, [x6, #16]
    stp     xzr, xzr, [x6, #32]
    stp     xzr, xzr, [x6, #48]
    ldr     x0, [x3, #0]
    mov     x7, #0
.Lsha1_copy_tail:
    cmp     x7, x1
    b.hs    .Lsha1_tail_done
    ldrb    w8, [x0, x7]
    strb    w8, [x6, x7]
    add     x7, x7, #1
    b       .Lsha1_copy_tail
.Lsha1_tail_done:
    mov     w8, #0x80
    strb    w8, [x6, x1]             // бит 1 после данных
    cmp     x1, #56
    b.lo    .Lsha1_with_len
    bl      sha1_compress            // остаток не влез: второй блок
    adrp    x6, sha1_blk
    add     x6, x6, :lo12:sha1_blk
    stp     xzr, xzr, [x6]
    stp     xzr, xzr, [x6, #16]
    stp     xzr, xzr, [x6, #32]
    stp     xzr, xzr, [x6, #48]
.Lsha1_with_len:
    adrp    x3, sha1_ctx
    add     x3, x3, :lo12:sha1_ctx
    ldr     x7, [x3, #24]
    lsl     x7, x7, #3               // полная длина в битах
    rev     x7, x7
    str     x7, [x6, #56]
    bl      sha1_compress

    adrp    x3, sha1_ctx
    add     x3, x3, :lo12:sha1_ctx
    ldr     x2, [x3, #16]            // буфер вывода
    adrp    x4, sha1_h
    add     x4, x4, :lo12:sha1_h
    mov     x5, #0
.Lsha1_store:
    cmp     x5, #20
    b.hs    .Lsha1_ret
    ldr     w6, [x4, x5]
    rev     w6, w6
    str     w6, [x2, x5]
    add     x5, x5, #4
    b       .Lsha1_store
.Lsha1_ret:
    ldr     x30, [x3, #32]
    ret
    .global sha1_end
sha1_end:

// Сжатие одного блока sha1_blk в состояние sha1_h (внутренняя функция).
// Регистры: x0-x13 (вызываемые), callee-saved не трогаются.
sha1_compress:
    adrp    x2, sha1_blk
    add     x2, x2, :lo12:sha1_blk
    adrp    x0, sha1_w
    add     x0, x0, :lo12:sha1_w
    mov     w1, #0
.Lsha1_wload:
    ldr     w9, [x2, x1, lsl #2]
    rev     w9, w9                   // big-endian слово блока
    str     w9, [x0, x1, lsl #2]
    add     w1, w1, #1
    cmp     w1, #16
    b.lo    .Lsha1_wload
    add     x2, x0, #64              // &W[16]
    mov     w1, #16
.Lsha1_wext:
    ldr     w9, [x2, #-12]           // W[t-3]
    ldr     w10, [x2, #-32]          // W[t-8]
    eor     w9, w9, w10
    ldr     w10, [x2, #-56]          // W[t-14]
    eor     w9, w9, w10
    ldr     w10, [x2, #-64]          // W[t-16]
    eor     w9, w9, w10
    ror     w9, w9, #31              // rol 1
    str     w9, [x2], #4
    add     w1, w1, #1
    cmp     w1, #80
    b.lo    .Lsha1_wext

    adrp    x3, sha1_h
    add     x3, x3, :lo12:sha1_h
    ldp     w4, w5, [x3]             // a, b
    ldp     w6, w7, [x3, #8]         // c, d
    ldr     w8, [x3, #16]            // e
    mov     w1, #0
.Lsha1_round:
    cmp     w1, #20
    b.lo    .Lsha1_f1
    cmp     w1, #40
    b.lo    .Lsha1_f2
    cmp     w1, #60
    b.lo    .Lsha1_f3
    eor     w9, w5, w6               // f = b^c^d
    eor     w9, w9, w7
    movz    w10, #0xC1D6
    movk    w10, #0xCA62, lsl #16
    b       .Lsha1_fdone
.Lsha1_f1:
    eor     w9, w6, w7               // Ch(b,c,d) = d ^ (b & (c^d))
    and     w9, w9, w5
    eor     w9, w9, w7
    movz    w10, #0x7999
    movk    w10, #0x5A82, lsl #16
    b       .Lsha1_fdone
.Lsha1_f2:
    eor     w9, w5, w6               // f = b^c^d
    eor     w9, w9, w7
    movz    w10, #0xEBA1
    movk    w10, #0x6ED9, lsl #16
    b       .Lsha1_fdone
.Lsha1_f3:
    orr     w9, w5, w6               // Maj(b,c,d) = (b&c) | (d & (b|c))
    and     w9, w9, w7
    and     w11, w5, w6
    orr     w9, w9, w11
    movz    w10, #0xBCDC
    movk    w10, #0x8F1B, lsl #16
.Lsha1_fdone:
    ror     w11, w4, #27             // rol5(a)
    add     w11, w11, w9             // + f
    add     w11, w11, w8             // + e
    add     w11, w11, w10            // + K
    ldr     w12, [x0, x1, lsl #2]    // + W[t]
    add     w11, w11, w12
    mov     w8, w7                   // e = d
    mov     w7, w6                   // d = c
    ror     w6, w5, #2               // c = rol30(b)
    mov     w5, w4                   // b = a
    mov     w4, w11                  // a = temp
    add     w1, w1, #1
    cmp     w1, #80
    b.lo    .Lsha1_round

    ldr     w9, [x3, #0]             // h0 += a
    add     w9, w9, w4
    str     w9, [x3, #0]
    ldr     w9, [x3, #4]
    add     w9, w9, w5
    str     w9, [x3, #4]
    ldr     w9, [x3, #8]
    add     w9, w9, w6
    str     w9, [x3, #8]
    ldr     w9, [x3, #12]
    add     w9, w9, w7
    str     w9, [x3, #12]
    ldr     w9, [x3, #16]
    add     w9, w9, w8
    str     w9, [x3, #16]
    ret

    .section .note.GNU-stack,"",%progbits
