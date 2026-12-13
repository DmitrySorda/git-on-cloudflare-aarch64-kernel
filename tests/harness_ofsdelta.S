// Харнесс OFS-расстояния для AArch64: без libc, только write/exit.
// Векторы — build/vectors_ofsdelta.inc (запись 24 байта):
//   .quad rel, ожидаемая длина, указатель на ожидаемые байты.
// Код выхода = число провалов (0 — всё совпало). Счётчик и таблица живут в
// callee-saved (x19-x28): попутно проверяется, что функция их не портит.

    .include "tests/harness_util.inc"

    .text
    .global _start
_start:
    adrp    x19, ofs_tab
    add     x19, x19, :lo12:ofs_tab
    adrp    x20, ofs_count
    add     x20, x20, :lo12:ofs_count
    ldr     x20, [x20]
    adrp    x26, ofs_buf             // буфер на 8 байт
    add     x26, x26, :lo12:ofs_buf
    mov     x22, #0                  // провалы
    mov     x28, #0                  // сколько случаев прогнано
    mov     x21, #0

.Lnext:
    cmp     x21, x20
    b.hs    .Lreport
    mov     x9, #24                  // запись таблицы
    mul     x23, x21, x9
    add     x23, x19, x23
    ldr     x0, [x23, #0]            // rel
    mov     x1, x26
    bl      ofs_delta_distance
    add     x28, x28, #1
    ldr     x24, [x23, #8]           // ожидаемая длина
    ldr     x25, [x23, #16]          // ожидаемые байты
    cmp     x0, x24
    b.ne    .Lfail
    mov     x6, #0
.Lcmp:
    cmp     x6, x24
    b.hs    .Ladv
    ldrb    w7, [x25, x6]
    ldrb    w8, [x26, x6]
    cmp     w7, w8
    b.ne    .Lfail
    add     x6, x6, #1
    b       .Lcmp
.Lfail:
    add     x22, x22, #1
.Ladv:
    add     x21, x21, #1
    b       .Lnext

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
    mov     x0, x28
    bl      hw_print_u64
    adrp    x1, msg_nl
    add     x1, x1, :lo12:msg_nl
    mov     x2, #1
    bl      hw_print_str
    mov     x0, #0
    bl      hw_exit

    .section .rodata
msg_pass:  .ascii "ofsdelta: PASS, случаев: "
    .set msg_pass_len, . - msg_pass
msg_fail:  .ascii "ofsdelta: FAIL, провалов: "
    .set msg_fail_len, . - msg_fail
msg_nl:    .ascii "\n"

    .section .bss
    .balign 8
ofs_buf:
    .space 8

    .section .note.GNU-stack,"",%progbits

    .include "build/vectors_ofsdelta.inc"
