// Харнесс sha256 для AArch64: без libc, только write/exit (Linux syscalls).
// Векторы — build/vectors_sha256.inc, запись 48 байт:
//   .quad ptr, len; 32 байт эталонного дайджеста; паддинг до 48.
// Код выхода = число провалов (0 — всё совпало). Эталон и буфер вывода держим
// в callee-saved (x24/x25) — попутно проверяем, что функция их не портит.

    .include "tests/harness_util.inc"

    .text
    .global _start
_start:
    adrp    x19, vec_tab
    add     x19, x19, :lo12:vec_tab
    adrp    x20, vec_count
    add     x20, x20, :lo12:vec_count
    ldr     x20, [x20]
    adrp    x25, digest_buf
    add     x25, x25, :lo12:digest_buf
    mov     x21, #0                  // номер случая
    mov     x22, #0                  // провалы
    mov     x28, #0                  // сколько случаев прогнано
.Lnext:
    cmp     x21, x20
    b.hs    .Lreport
    mov     x23, #48
    mul     x23, x21, x23
    add     x23, x19, x23
    add     x24, x23, #16            // эталон дайджеста — в callee-saved
    ldr     x0, [x23, #0]            // данные
    ldr     x1, [x23, #8]            // длина
    mov     x2, x25                  // буфер вывода
    bl      sha256
    add     x28, x28, #1
    mov     x6, #0
.Lcmp:
    cmp     x6, #32
    b.hs    .Ladvance
    ldrb    w7, [x24, x6]
    ldrb    w8, [x25, x6]
    cmp     w7, w8
    b.ne    .Lfail
    add     x6, x6, #1
    b       .Lcmp
.Lfail:
    add     x22, x22, #1
.Ladvance:
    add     x21, x21, #1
    b       .Lnext
.Lreport:
    cbz     x22, .Lpass
    adrp    x1, msg_fail
    add     x1, x1, :lo12:msg_fail
    mov     x2, #32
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
    mov     x2, #30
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
msg_pass:  .ascii "sha256: PASS, случаев: "
msg_fail:  .ascii "sha256: FAIL, провалов: "
msg_nl:    .ascii "\n"

    .section .bss
    .balign 8
digest_buf:
    .space 64

    .section .note.GNU-stack,"",%progbits

    .include "build/vectors_sha256.inc"
