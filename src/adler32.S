// Adler-32 (RFC 1950), модуль 65521, блоками по NMAX = 5552 байта — порт на AArch64.
//
// Контракт совпадает с x86-64 ядром (docs/CONTRACT.md основной репы):
//   adler32_update: x0 = adler (a в младших 16 битах, b в старших),
//                   x1 = указатель на байты, x2 = start включ., x3 = end исключ.;
//                   результат x0 = накопленный adler.
//
// Блочная обработка как в zlib: длина = end - start, блок не больше NMAX = 5552
// байт (гарантия 255*n*(n+1)/2 + (n+1)*(65521-1) < 2^32, поэтому 32-битные
// аккумуляторы a и b за блок не переполняются). Внутри блока — по 16 байт за
// итерацию без ветвления на байт, хвост блока (0..15) — ступенями 8/4/2/1 по
// битам остатка; модуль 65521 берётся один раз на блок (два udiv + msub).
// Пустой и «обратный» диапазон (start >= end) — adler возвращается как есть.
//
// Регистры: x0-x10 (все вызываемые). Стек не используется, callee-saved
// (x19-x28, fp, lr) не трогаются.

    .text
    .align 4
    .global adler32_update
adler32_update:
    mov     w4, w0
    and     w4, w4, #0xFFFF          // a = adler & 0xFFFF
    lsr     w5, w0, #16              // b = adler >> 16
    and     w5, w5, #0xFFFF
    cmp     x3, x2
    b.ls    .Lad_done                // пустой или обратный диапазон
    add     x1, x1, x2               // первый байт диапазона
    sub     x6, x3, x2               // длина
    mov     w7, #65521               // делитель модуля
.Lad_block:
    mov     x8, x6
    mov     x9, #5552
    cmp     x8, x9
    b.ls    .Lad_have
    mov     x8, x9                   // блок не длиннее NMAX
.Lad_have:
    sub     x6, x6, x8               // остаток после блока
    lsr     x10, x8, #4              // групп по 16 байт
    cbz     x10, .Lad_tail
.Lad_g16:
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    subs    x10, x10, #1             // x1 уже сдвинут post-index'ом
    b.ne    .Lad_g16
.Lad_tail:
    and     x10, x8, #15             // хвост блока: ступени по битам остатка (маску
                                     // держим в x10: w9 занят байтом)
    cbz     x10, .Lad_reduce
    tbz     w10, #3, .Lad_t4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
.Lad_t4:
    tbz     w10, #2, .Lad_t2
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
.Lad_t2:
    tbz     w10, #1, .Lad_t1
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
.Lad_t1:
    tbz     w10, #0, .Lad_reduce
    ldrb    w9, [x1], #1
    add     w4, w4, w9
    add     w5, w5, w4
.Lad_reduce:
    udiv    w9, w5, w7               // b %= 65521
    msub    w5, w9, w7, w5
    udiv    w9, w4, w7               // a %= 65521
    msub    w4, w9, w7, w4
    cbnz    x6, .Lad_block           // следующий блок
.Lad_done:
    lsl     w5, w5, #16
    orr     w0, w5, w4
    ret
    .global adler32_update_end
adler32_update_end:

    .section .note.GNU-stack,"",%progbits
