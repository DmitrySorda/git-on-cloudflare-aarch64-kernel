// Харнесс модуля pack для AArch64: без libc, только write/exit.
// Векторы — build/vectors_pack.inc (пять таблиц по числу функций):
//   pack_hdr_tab:     24 байта: число объектов, ожидаемые байты, длина;
//   pack_oh_tab:      32 байта: тип, размер, ожидаемые байты, длина;
//   pack_entry_tab:   48 байт: тип, размер, данные, их длина, ожидаемые
//                     байты, длина;
//   pack_delta_tab:   48 байт: размер дельты, расстояние, данные дельты,
//                     их длина, ожидаемые байты, длина;
//   pack_trailer_tab: 32 байта: пак, его длина, ожидаемый SHA-1, длина.
// Код выхода = число провалов (0 — всё совпало). Счётчик, индекс и буфер
// живут в callee-saved (x19-x28): попутно проверяется, что функции их не
// портят.

    .include "tests/harness_util.inc"

    .text
    .global _start
_start:
    adrp    x26, pk_buf
    add     x26, x26, :lo12:pk_buf
    mov     x22, #0                  // провалы
    mov     x28, #0                  // сколько случаев прогнано

    // --- pack_header ---
    adrp    x19, pack_hdr_tab
    add     x19, x19, :lo12:pack_hdr_tab
    adrp    x20, pack_hdr_count
    add     x20, x20, :lo12:pack_hdr_count
    ldr     x20, [x20]
    mov     x21, #0
.Lh_loop:
    cmp     x21, x20
    b.hs    .Lh_done
    mov     x9, #24
    mul     x23, x21, x9
    add     x23, x19, x23
    ldr     x0, [x23, #0]            // число объектов
    mov     x1, x26
    bl      pack_header
    add     x28, x28, #1
    ldr     x24, [x23, #16]
    cmp     x0, x24
    b.ne    .Lh_fail
    mov     x0, x26
    ldr     x1, [x23, #8]
    mov     x2, x24
    bl      .Lcmp
    cbz     w3, .Lh_next
.Lh_fail:
    add     x22, x22, #1
.Lh_next:
    add     x21, x21, #1
    b       .Lh_loop
.Lh_done:

    // --- pack_obj_header ---
    adrp    x19, pack_oh_tab
    add     x19, x19, :lo12:pack_oh_tab
    adrp    x20, pack_oh_count
    add     x20, x20, :lo12:pack_oh_count
    ldr     x20, [x20]
    mov     x21, #0
.Lo_loop:
    cmp     x21, x20
    b.hs    .Lo_done
    lsl     x23, x21, #5             // 32 байта на запись
    add     x23, x19, x23
    ldr     w0, [x23, #0]
    ldr     w1, [x23, #8]
    mov     x2, x26
    bl      pack_obj_header
    add     x28, x28, #1
    ldr     x24, [x23, #24]
    cmp     x0, x24
    b.ne    .Lo_fail
    mov     x0, x26
    ldr     x1, [x23, #16]
    mov     x2, x24
    bl      .Lcmp
    cbz     w3, .Lo_next
.Lo_fail:
    add     x22, x22, #1
.Lo_next:
    add     x21, x21, #1
    b       .Lo_loop
.Lo_done:

    // --- pack_entry ---
    adrp    x19, pack_entry_tab
    add     x19, x19, :lo12:pack_entry_tab
    adrp    x20, pack_entry_count
    add     x20, x20, :lo12:pack_entry_count
    ldr     x20, [x20]
    mov     x21, #0
.Le_loop:
    cmp     x21, x20
    b.hs    .Le_done
    mov     x9, #48
    mul     x23, x21, x9
    add     x23, x19, x23
    ldr     w0, [x23, #0]            // тип
    ldr     w1, [x23, #8]            // размер
    ldr     x2, [x23, #16]           // данные
    mov     x3, x26
    bl      pack_entry
    add     x28, x28, #1
    ldr     x24, [x23, #40]
    cmp     x0, x24
    b.ne    .Le_fail
    mov     x0, x26
    ldr     x1, [x23, #32]
    mov     x2, x24
    bl      .Lcmp
    cbz     w3, .Le_next
.Le_fail:
    add     x22, x22, #1
.Le_next:
    add     x21, x21, #1
    b       .Le_loop
.Le_done:

    // --- pack_entry_delta ---
    adrp    x19, pack_delta_tab
    add     x19, x19, :lo12:pack_delta_tab
    adrp    x20, pack_delta_count
    add     x20, x20, :lo12:pack_delta_count
    ldr     x20, [x20]
    mov     x21, #0
.Ld_loop:
    cmp     x21, x20
    b.hs    .Ld_done
    mov     x9, #48
    mul     x23, x21, x9
    add     x23, x19, x23
    ldr     w0, [x23, #0]            // размер дельты
    ldr     w1, [x23, #8]            // расстояние до базы
    ldr     x2, [x23, #16]           // данные дельты
    mov     x3, x26
    bl      pack_entry_delta
    add     x28, x28, #1
    ldr     x24, [x23, #40]
    cmp     x0, x24
    b.ne    .Ld_fail
    mov     x0, x26
    ldr     x1, [x23, #32]
    mov     x2, x24
    bl      .Lcmp
    cbz     w3, .Ld_next
.Ld_fail:
    add     x22, x22, #1
.Ld_next:
    add     x21, x21, #1
    b       .Ld_loop
.Ld_done:

    // --- pack_trailer ---
    adrp    x19, pack_trailer_tab
    add     x19, x19, :lo12:pack_trailer_tab
    adrp    x20, pack_trailer_count
    add     x20, x20, :lo12:pack_trailer_count
    ldr     x20, [x20]
    mov     x21, #0
.Lt_loop:
    cmp     x21, x20
    b.hs    .Lt_done
    lsl     x23, x21, #5
    add     x23, x19, x23
    ldr     x0, [x23, #0]            // пак
    ldr     x1, [x23, #8]            // его длина
    mov     x2, x26
    bl      pack_trailer
    add     x28, x28, #1
    ldr     x24, [x23, #24]
    cmp     x0, x24
    b.ne    .Lt_fail
    mov     x0, x26
    ldr     x1, [x23, #16]
    mov     x2, x24
    bl      .Lcmp
    cbz     w3, .Lt_next
.Lt_fail:
    add     x22, x22, #1
.Lt_next:
    add     x21, x21, #1
    b       .Lt_loop
.Lt_done:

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

// .Lcmp: x0 = фактические байты, x1 = ожидаемые, x2 = длина.
// w3 = 0 — совпало, 1 — нет. Меняет x0, x1, x2, w4, w5.
.Lcmp:
    cbz     x2, .Lcmp_eq
.Lcmp_loop:
    ldrb    w4, [x0]
    ldrb    w5, [x1]
    cmp     w4, w5
    b.ne    .Lcmp_ne
    add     x0, x0, #1
    add     x1, x1, #1
    sub     x2, x2, #1
    cbnz    x2, .Lcmp_loop
.Lcmp_eq:
    mov     w3, #0
    ret
.Lcmp_ne:
    mov     w3, #1
    ret

    .section .rodata
msg_pass:  .ascii "pack: PASS, случаев: "
    .set msg_pass_len, . - msg_pass
msg_fail:  .ascii "pack: FAIL, провалов: "
    .set msg_fail_len, . - msg_fail
msg_nl:    .ascii "\n"

    .section .bss
    .balign 8
pk_buf:
    .space 8192

    .section .note.GNU-stack,"",%progbits

    .include "build/vectors_pack.inc"
