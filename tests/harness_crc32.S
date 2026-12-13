// Харнесс crc32 для AArch64: без libc, только write/exit (Linux syscalls).
// Векторы — build/vectors.inc, запись 64 байта:
//   .quad ptr, start, end, crc0; .word exp_internal, exp_final; паддинг.
// Код выхода = число провалов (0 — всё совпало).
// Ожидания держим в callee-saved (x24/x25) — попутно проверяем, что функция
// не портит x19–x28, как обещает контракт.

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
.Lnext:
    cmp     x21, x20
    b.hs    .Lreport
    lsl     x23, x21, #6
    add     x23, x19, x23
    ldr     x1, [x23, #0]
    ldr     x2, [x23, #8]
    ldr     x3, [x23, #16]
    ldr     w24, [x23, #32]
    ldr     w25, [x23, #36]
    ldr     w0, [x23, #24]
    bl      crc32_update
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
    mov     x0, x22
    and     x0, x0, #0xFF
    mov     x8, #93
    svc     #0
    .section .note.GNU-stack,"",%progbits

    .include "build/vectors.inc"
