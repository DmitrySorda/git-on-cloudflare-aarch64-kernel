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

    // записать поток результатов и выйти
    adrp    x1, buf_out
    add     x1, x1, :lo12:buf_out
    sub     x2, x19, x1              // сколько накопилось
    mov     x0, #1
    mov     x8, #64
    svc     #0
    mov     x0, #0
    bl      hw_exit

// .Lb64: разобрать base64 (x0 = вход, x1 = длина), результат — 8 байт в поток.
.Lb64:
    stp     x29, x30, [sp, #-16]!
    adrp    x2, buf_tmp
    add     x2, x2, :lo12:buf_tmp
    bl      b64_decode
    str     x0, [x19], #8
    ldp     x29, x30, [sp], #16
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
buf_a:   .space 11104
buf_b:   .space 1000
buf_tmp: .space 128
buf_out: .space 512

    .section .note.GNU-stack,"",%progbits
