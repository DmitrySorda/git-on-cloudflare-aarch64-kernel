// Харнесс сжатия (deflate) для AArch64: без libc, только write/exit.
// Векторы — build/vectors_deflate.inc (запись 96 байт, 12 quad):
//   вход, длина входа, поток фикс, его длина, поток дин, его длина,
//   поток мног, его длина, предел блока, поток с малым пределом, его длина,
//   малый предел.
//
// На каждый вход четыре прогона (проверки двух видов):
//   1. deflate_fixed   — байты совпадают с эталоном (эталон разжат zlib в
//                        tools/vectors_deflate.py, то есть заведомо верен);
//   2. deflate_dyn     — то же;
//   3. deflate_dyn_lim с пределом 4096 — несколько блоков на крупных данных;
//   4. deflate_dyn_lim с пределом 100 — блоки по сотне байт, тогда цепочки
//      LZ77 переходят через границу блока.
// Затем каждый поток РАЗЖИМАЕТСЯ модулем inflate этого же ядра и сверяется
// с входом: сжатие и разжатие проверяются друг на друге, без zlib.
//
// Код выхода = число провалов (0 — всё совпало). Таблицы и счётчики живут в
// callee-saved (x19-x28): попутно проверяется, что функции их не портят.

    .include "tests/harness_util.inc"

    .text
    .global _start
_start:
    mov     x22, #0                  // провалы
    mov     x23, #0                  // сколько проверок прогнано
    adrp    x19, defl_tab
    add     x19, x19, :lo12:defl_tab
    adrp    x20, defl_count
    add     x20, x20, :lo12:defl_count
    ldr     x20, [x20]
    mov     x21, #0

.Lnext:
    cmp     x21, x20
    b.hs    .Lreport
    mov     x24, #96                 // запись таблицы
    mul     x24, x21, x24
    add     x24, x19, x24
    ldr     x25, [x24, #0]           // вход
    ldr     x26, [x24, #8]           // длина входа

    // --- 1. фиксированный блок ---
    mov     x0, x25
    mov     x1, x26
    adrp    x2, defl_buf
    add     x2, x2, :lo12:defl_buf
    bl      deflate_fixed
    ldr     x9, [x24, #24]
    ldr     x10, [x24, #16]
    bl      .Lcheck
    // --- 2. динамический блок ---
    mov     x0, x25
    mov     x1, x26
    adrp    x2, defl_buf
    add     x2, x2, :lo12:defl_buf
    bl      deflate_dyn
    ldr     x9, [x24, #40]
    ldr     x10, [x24, #32]
    bl      .Lcheck
    // --- 3. несколько блоков по пределу из таблицы ---
    mov     x0, x25
    mov     x1, x26
    adrp    x2, defl_buf
    add     x2, x2, :lo12:defl_buf
    ldr     w3, [x24, #64]
    bl      deflate_dyn_lim
    ldr     x9, [x24, #56]
    ldr     x10, [x24, #48]
    bl      .Lcheck
    // --- 4. блоки по сотне байт ---
    mov     x0, x25
    mov     x1, x26
    adrp    x2, defl_buf
    add     x2, x2, :lo12:defl_buf
    ldr     w3, [x24, #88]
    bl      deflate_dyn_lim
    ldr     x9, [x24, #80]
    ldr     x10, [x24, #72]
    bl      .Lcheck

    add     x21, x21, #1
    b       .Lnext

// .Lcheck: x0 = длина потока от ядра, x9 = эталонная длина, x10 = эталон.
// Сверяет длину, байты и разжимает поток модулем inflate (crude round trip).
// w0 = 0 — провалов нет.
.Lcheck:
    stp     x29, x30, [sp, #-16]!
    mov     x11, x0                  // сколько записало ядро
    add     x23, x23, #2             // две проверки: байты и обратный разбор
    cmp     x11, x9
    b.ne    .Lcheck_len
    // побайтовое сравнение потока с эталоном
    adrp    x12, defl_buf
    add     x12, x12, :lo12:defl_buf
    mov     x13, #0
.Lcheck_bytes:
    cmp     x13, x9
    b.hs    .Lcheck_round
    ldrb    w14, [x12, x13]
    ldrb    w15, [x10, x13]
    cmp     w14, w15
    b.ne    .Lcheck_len
    add     x13, x13, #1
    b       .Lcheck_bytes
.Lcheck_len:
    add     x22, x22, #1
    b       .Lcheck_ret
.Lcheck_round:
    // разжать своим inflate и сверить с входом
    adrp    x0, defl_buf
    add     x0, x0, :lo12:defl_buf
    mov     x1, x11
    adrp    x2, round_buf
    add     x2, x2, :lo12:round_buf
    bl      inflate
    cmp     x0, x26                  // длина вывода == длина входа
    b.ne    .Lcheck_rfail
    mov     x13, #0
.Lcheck_rbytes:
    cmp     x13, x26
    b.hs    .Lcheck_ret
    adrp    x12, round_buf
    add     x12, x12, :lo12:round_buf
    ldrb    w14, [x12, x13]
    ldrb    w15, [x25, x13]
    cmp     w14, w15
    b.ne    .Lcheck_rfail
    add     x13, x13, #1
    b       .Lcheck_rbytes
.Lcheck_rfail:
    add     x22, x22, #1
.Lcheck_ret:
    ldp     x29, x30, [sp], #16
    ret

.Lreport:
    cbz     x22, .Lpass
    adrp    x1, msg_fail
    add     x1, x1, :lo12:msg_fail
    mov     x2, #msg_fail_len
    bl      hw_print_str
    mov     x0, x22
    bl      hw_print_u64
    adrp    x1, msg_nl
    add     x1, x1, :lo12:msg_nl
    mov     x2, #1
    bl      hw_print_str
    mov     x0, x22
    bl      hw_exit
.Lpass:
    adrp    x1, msg_pass
    add     x1, x1, :lo12:msg_pass
    mov     x2, #msg_pass_len
    bl      hw_print_str
    mov     x0, x23
    bl      hw_print_u64
    adrp    x1, msg_nl
    add     x1, x1, :lo12:msg_nl
    mov     x2, #1
    bl      hw_print_str
    mov     x0, #0
    bl      hw_exit

    .section .rodata
msg_pass:  .ascii "deflate: PASS, случаев: "
    .set msg_pass_len, . - msg_pass
msg_fail:  .ascii "deflate: FAIL, провалов: "
    .set msg_fail_len, . - msg_fail
msg_nl:    .ascii "\n"

    .section .bss
    .balign 8
defl_buf:  .space 200000             // вывод сжатия (2*вход + запас)
round_buf: .space 140000             // вывод обратного разбора

    .section .note.GNU-stack,"",%progbits

    .include "build/vectors_deflate.inc"
