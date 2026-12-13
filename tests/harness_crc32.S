// Харнесс crc32 для AArch64: без libc, только write/exit (Linux syscalls).
// Векторы — build/vectors.inc, запись 64 байта:
//   .quad ptr, start, end, crc0; .word exp_internal, exp_final; паддинг.
// Код выхода = число провалов (0 — всё совпало). Ожидания держим в
// callee-saved (x24/x25) — попутно проверяем, что функция не портит x19–x28.

    .include "tests/harness_util.inc"

    .text
    .global _start
_start:
    adrp    x19, vec_tab
    add     x19, x19, :lo12:vec_tab
    adrp    x20, vec_count
    add     x20, x20, :lo12:vec_count
    ldr     x20, [x20]
    mov     x21, #0
    mov     x22, #0
    mov     x28, #0                  // сколько случаев прогнано
.Lnext:
    cmp     x21, x20
    b.hs    .Lreport
    lsl     x23, x21, #6
    add     x23, x19, x23
    ldr     x1, [x23, #0]
    ldr     x2, [x23, #8]
    ldr     x3, [x23, #16]
    ldr     w24, [x23, #32]          // эталон внутреннего crc
    ldr     w25, [x23, #36]          // эталон финального crc
    ldr     w0, [x23, #24]
    bl      crc32_update
    add     x28, x28, #1
    cmp     w0, w24
    b.eq    .Lcheck_fin
    add     x22, x22, #1
.Lcheck_fin:
    bl      crc32_finish
    cmp     w0, w25
    b.eq    .Ladvance
    add     x22, x22, #1
.Ladvance:
    add     x21, x21, #1
    b       .Lnext
.Lreport:
    cbz     x22, .Lpass
    adrp    x1, msg_fail
    add     x1, x1, :lo12:msg_fail
    mov     x2, #31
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
    mov     x2, #29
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
msg_pass:  .ascii "crc32: PASS, случаев: "
msg_fail:  .ascii "crc32: FAIL, провалов: "
msg_nl:    .ascii "\n"

    .section .note.GNU-stack,"",%progbits

    .include "build/vectors.inc"
