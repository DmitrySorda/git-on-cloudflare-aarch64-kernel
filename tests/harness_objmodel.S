// Харнесс объектной модели для AArch64: без libc, только write/exit.
// Векторы — build/vectors_objmodel.inc (шесть таблиц):
//   om_parse_tab:  32 байта: данные, длина, ожидаемый тип, смещение тела;
//   om_encode_tab: 32 байта: тип, размер, ожидаемые байты, длина (0 — отказ);
//   om_h2b_tab:    24 байта: 40 hex, ожидаемые 20 байт, флаг успеха;
//   om_b2h_tab:    16 байт: 20 байт, ожидаемые 40 hex;
//   om_cns_tab:    40 байт: тело коммита, длина, число полей, массив типов,
//                  склеенные 40-байтные hex полей;
//   om_cts_tab:    32 байта: тело коммита, длина, флаг, ожидаемые 20 байт.
// Код выхода = число провалов (0 — всё совпало).

    .include "tests/harness_util.inc"

    .text
    .global _start
_start:
    adrp    x26, om_buf
    add     x26, x26, :lo12:om_buf
    mov     x22, #0                  // провалы
    mov     x28, #0                  // сколько случаев прогнано

    // --- obj_parse_header ---
    adrp    x19, om_parse_tab
    add     x19, x19, :lo12:om_parse_tab
    adrp    x20, om_parse_count
    add     x20, x20, :lo12:om_parse_count
    ldr     x20, [x20]
    mov     x21, #0
.Lp_loop:
    cmp     x21, x20
    b.hs    .Lp_done
    lsl     x23, x21, #5
    add     x23, x19, x23
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    bl      obj_parse_header
    add     x28, x28, #1
    ldr     x24, [x23, #16]
    cmp     x0, x24
    b.ne    .Lp_fail
    ldr     x24, [x23, #24]
    cmp     x1, x24
    b.eq    .Lp_next
.Lp_fail:
    add     x22, x22, #1
.Lp_next:
    add     x21, x21, #1
    b       .Lp_loop
.Lp_done:

    // --- obj_header_encode ---
    adrp    x19, om_encode_tab
    add     x19, x19, :lo12:om_encode_tab
    adrp    x20, om_encode_count
    add     x20, x20, :lo12:om_encode_count
    ldr     x20, [x20]
    mov     x21, #0
.Le_loop:
    cmp     x21, x20
    b.hs    .Le_done
    lsl     x23, x21, #5
    add     x23, x19, x23
    ldr     w0, [x23, #0]
    ldr     w1, [x23, #8]
    mov     x2, x26
    bl      obj_header_encode
    add     x28, x28, #1
    ldr     x24, [x23, #24]
    cmp     x0, x24
    b.ne    .Le_fail
    mov     x0, x26
    ldr     x1, [x23, #16]
    mov     x2, x24
    bl      .Lcmp
    cbz     w3, .Le_next
.Le_fail:
    add     x22, x22, #1
.Le_next:
    add     x21, x21, #1
    b       .Le_loop
.Le_done:

    // --- sha_hex_to_bin ---
    adrp    x19, om_h2b_tab
    add     x19, x19, :lo12:om_h2b_tab
    adrp    x20, om_h2b_count
    add     x20, x20, :lo12:om_h2b_count
    ldr     x20, [x20]
    mov     x21, #0
.Lh_loop:
    cmp     x21, x20
    b.hs    .Lh_done
    mov     x9, #24
    mul     x23, x21, x9
    add     x23, x19, x23
    ldr     x0, [x23, #0]
    mov     x1, x26
    bl      sha_hex_to_bin
    add     x28, x28, #1
    ldr     x24, [x23, #16]
    cmp     x0, x24
    b.ne    .Lh_fail
    cbz     x24, .Lh_next           // отказ: буфер не проверяем
    mov     x0, x26
    ldr     x1, [x23, #8]
    mov     x2, #20
    bl      .Lcmp
    cbz     w3, .Lh_next
.Lh_fail:
    add     x22, x22, #1
.Lh_next:
    add     x21, x21, #1
    b       .Lh_loop
.Lh_done:

    // --- sha_bin_to_hex ---
    adrp    x19, om_b2h_tab
    add     x19, x19, :lo12:om_b2h_tab
    adrp    x20, om_b2h_count
    add     x20, x20, :lo12:om_b2h_count
    ldr     x20, [x20]
    mov     x21, #0
.Lb_loop:
    cmp     x21, x20
    b.hs    .Lb_done
    lsl     x23, x21, #4
    add     x23, x19, x23
    ldr     x0, [x23, #0]
    mov     x1, x26
    bl      sha_bin_to_hex
    add     x28, x28, #1
    cmp     x0, #1
    b.ne    .Lb_fail
    mov     x0, x26
    ldr     x1, [x23, #8]
    mov     x2, #40
    bl      .Lcmp
    cbz     w3, .Lb_next
.Lb_fail:
    add     x22, x22, #1
.Lb_next:
    add     x21, x21, #1
    b       .Lb_loop
.Lb_done:

    // --- commit_next_sha ---
    adrp    x19, om_cns_tab
    add     x19, x19, :lo12:om_cns_tab
    adrp    x20, om_cns_count
    add     x20, x20, :lo12:om_cns_count
    ldr     x20, [x20]
    mov     x21, #0                  // номер тела
.Lc_body:
    cmp     x21, x20
    b.hs    .Lc_done
    mov     x9, #40
    mul     x23, x21, x9
    add     x23, x19, x23
    ldr     x27, [x23, #16]          // сколько полей ждём
    ldr     x9, [x23, #24]           // массив типов
    ldr     x10, [x23, #32]          // склеенные hex
    mov     x25, #0                  // курсор
    mov     x24, #0                  // номер поля
.Lc_field:
    cmp     x24, x27
    b.hs    .Lc_end
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    mov     x2, x25
    bl      commit_next_sha
    add     x28, x28, #1
    cbz     x0, .Lc_fail             // поле ожидалось, а его нет
    ldr     x9, [x23, #24]
    ldr     x10, [x23, #32]
    ldr     x11, [x9, x24, lsl #3]   // ожидаемый тип
    cmp     x1, x11
    b.ne    .Lc_fail
    mov     x25, x2                  // курсор для следующего вызова
    mov     x9, #40
    mul     x11, x24, x9
    add     x1, x10, x11
    mov     x2, #40
    bl      .Lcmp
    cbnz    w3, .Lc_fail
    add     x24, x24, #1
    b       .Lc_field
.Lc_end:
    // полей больше нет: следующий вызов обязан вернуть 0
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    mov     x2, x25
    bl      commit_next_sha
    add     x28, x28, #1
    cbz     x0, .Lc_next
.Lc_fail:
    add     x22, x22, #1
.Lc_next:
    add     x21, x21, #1
    b       .Lc_body
.Lc_done:

    // --- commit_tree_sha ---
    adrp    x19, om_cts_tab
    add     x19, x19, :lo12:om_cts_tab
    adrp    x20, om_cts_count
    add     x20, x20, :lo12:om_cts_count
    ldr     x20, [x20]
    mov     x21, #0
.Lt_loop:
    cmp     x21, x20
    b.hs    .Lt_done
    lsl     x23, x21, #5
    add     x23, x19, x23
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    mov     x2, x26
    bl      commit_tree_sha
    add     x28, x28, #1
    ldr     x24, [x23, #16]
    cmp     x0, x24
    b.ne    .Lt_fail
    cbz     x24, .Lt_next
    mov     x0, x26
    ldr     x1, [x23, #24]
    mov     x2, #20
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
// w3 = 0 — совпало, 1 — нет.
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
msg_pass:  .ascii "objmodel: PASS, случаев: "
    .set msg_pass_len, . - msg_pass
msg_fail:  .ascii "objmodel: FAIL, провалов: "
    .set msg_fail_len, . - msg_fail
msg_nl:    .ascii "\n"

    .section .bss
    .balign 8
om_buf:
    .space 128

    .section .note.GNU-stack,"",%progbits

    .include "build/vectors_objmodel.inc"
