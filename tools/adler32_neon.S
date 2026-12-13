// ЭКСПЕРИМЕНТ: NEON-версия adler32 (32 байта за итерацию, uaddlp/mul/uaddw).
// Под qemu-aarch64 она МЕДЛЕННЕЕ скалярной (+12,1/+9,0/+14,3/+4,8 % на четырёх
// нагрузках: векторные инструкции в TCG идут через хелпер). Скаляр оставлен
// в src/adler32.S; эту версию мерить на РЕАЛЬНОМ железе (телефон) и только при
// выигрыше — включать (срез 33, отчёт build/opt2-aarch64-progress.md).
// NEON-версия adler32_update: 32 байта за итерацию векторного цикла.
    .text
    .align 4
    .global adler32_update
adler32_update:
    mov     w4, w0
    and     w4, w4, #0xFFFF
    lsr     w5, w0, #16
    and     w5, w5, #0xFFFF
    cmp     x3, x2
    b.ls    .Lad_done
    add     x1, x1, x2
    sub     x6, x3, x2
    mov     w7, #65521
.Lad_block:
    mov     x8, x6
    mov     x9, #5552
    cmp     x8, x9
    b.ls    .Lad_have
    mov     x8, x9
.Lad_have:
    sub     x6, x6, x8
    lsr     x10, x8, #5
    cbz     x10, .Lad_tail
    movi    v4.16b, #0
    movi    v5.16b, #0
    ins     v4.s[0], w4
    ins     v5.s[0], w5
    adrp    x12, .Lad_w32
    add     x12, x12, :lo12:.Lad_w32
    ldp     q16, q17, [x12]
    ldp     q18, q19, [x12, #32]
    and     x11, x8, #31
.Lad_v32:
    ldp     q0, q1, [x1], #32
    shl     v6.4s, v4.4s, #5
    add     v5.4s, v5.4s, v6.4s
    uaddlp  v2.8h, v0.16b
    uaddlp  v3.8h, v1.16b
    uaddlp  v2.4s, v2.8h
    uaddlp  v3.4s, v3.8h
    add     v2.4s, v2.4s, v3.4s
    add     v4.4s, v4.4s, v2.4s
    ushll   v6.8h, v0.8b, #0
    ushll2  v7.8h, v0.16b, #0
    mul     v6.8h, v6.8h, v16.8h
    mul     v7.8h, v7.8h, v17.8h
    uaddw   v5.4s, v5.4s, v6.4h
    uaddw2  v5.4s, v5.4s, v6.8h
    uaddw   v5.4s, v5.4s, v7.4h
    uaddw2  v5.4s, v5.4s, v7.8h
    ushll   v6.8h, v1.8b, #0
    ushll2  v7.8h, v1.16b, #0
    mul     v6.8h, v6.8h, v18.8h
    mul     v7.8h, v7.8h, v19.8h
    uaddw   v5.4s, v5.4s, v6.4h
    uaddw2  v5.4s, v5.4s, v6.8h
    uaddw   v5.4s, v5.4s, v7.4h
    uaddw2  v5.4s, v5.4s, v7.8h
    subs    x10, x10, #1
    b.ne    .Lad_v32
    addv    s6, v4.4s
    umov    w4, v6.s[0]
    addv    s7, v5.4s
    umov    w5, v7.s[0]
    mov     x8, x11
    cbz     x8, .Lad_reduce
.Lad_tail:
    lsr     x10, x8, #4
    cbz     x10, .Lad_bits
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
    subs    x10, x10, #1
    b.ne    .Lad_g16
.Lad_bits:
    and     x10, x8, #15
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
    udiv    w9, w5, w7
    msub    w5, w9, w7, w5
    udiv    w9, w4, w7
    msub    w4, w9, w7, w4
    cbnz    x6, .Lad_block
.Lad_done:
    lsl     w5, w5, #16
    orr     w0, w5, w4
    ret
    .global adler32_update_end
adler32_update_end:

    .section .rodata
    .align 4
.Lad_w32: .hword 32, 31, 30, 29, 28, 27, 26, 25
.Lad_w24: .hword 24, 23, 22, 21, 20, 19, 18, 17
.Lad_w16: .hword 16, 15, 14, 13, 12, 11, 10, 9
.Lad_w8:  .hword 8, 7, 6, 5, 4, 3, 2, 1

    .section .note.GNU-stack,"",%progbits
