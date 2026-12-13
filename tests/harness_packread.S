// Харнесс разбора packfile для AArch64: без libc, только write/exit.
// Векторы — build/vectors_packread.inc (таблицы по числу функций):
//   pr_hdr_tab: 40 байт: пак, длина, ожидаемый флаг, версия, число объектов;
//   pr_nh_tab:  56 байт: пак, длина, курсор, ожидаемый флаг, тип, размер,
//               смещение курсора от начала пака;
//   pr_ofs_tab: 48 байт: пак, длина, курсор, ожидаемый флаг, расстояние,
//               смещение курсора;
//   pr_ref_tab: 48 байт: пак, длина, курсор, ожидаемый флаг, смещение
//               указателя на SHA базы (0xFFFFFFFF — указателя нет), смещение
//               курсора;
//   pr_inf_tab: 72 байта: пак, длина, смещение границы записи, смещение
//               курсора, вместимость, ожидаемый код, тело, длина тела,
//               смещение первого байта за потоком (0xFFFFFFFF — не сверять).
// При коде < 0 тело и указатель не сверяются.
//
// Код выхода = число провалов (0 — всё совпало). Счётчики и указатели живут
// в callee-saved (x19-x28): попутно проверяется, что функции их не портят.

    .include "tests/harness_util.inc"

    .equ NO_CHECK, 0xFFFFFFFF

    .text
    .global _start
_start:
    adrp    x26, pr_buf
    add     x26, x26, :lo12:pr_buf
    mov     x22, #0                  // провалы
    mov     x28, #0                  // сколько случаев прогнано

    // --- pack_read_header ---
    adrp    x19, pr_hdr_tab
    add     x19, x19, :lo12:pr_hdr_tab
    adrp    x20, pr_hdr_count
    add     x20, x20, :lo12:pr_hdr_count
    ldr     x20, [x20]
    mov     x21, #0
.Lh_loop:
    cmp     x21, x20
    b.hs    .Lh_done
    mov     x9, #40
    mul     x23, x21, x9
    add     x23, x19, x23
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    bl      pack_read_header
    add     x28, x28, #1
    ldr     x9, [x23, #16]
    cmp     x0, x9
    b.ne    .Lh_fail
    cbz     x0, .Lh_next             // отказ: версия и число не сверяются
    ldr     x9, [x23, #24]
    cmp     x1, x9
    b.ne    .Lh_fail
    ldr     x9, [x23, #32]
    cmp     x2, x9
    b.ne    .Lh_fail
    b       .Lh_next
.Lh_fail:
    add     x22, x22, #1
.Lh_next:
    add     x21, x21, #1
    b       .Lh_loop
.Lh_done:

    // --- pack_next_header ---
    adrp    x19, pr_nh_tab
    add     x19, x19, :lo12:pr_nh_tab
    adrp    x20, pr_nh_count
    add     x20, x20, :lo12:pr_nh_count
    ldr     x20, [x20]
    mov     x21, #0
.Ln_loop:
    cmp     x21, x20
    b.hs    .Ln_done
    mov     x9, #56
    mul     x23, x21, x9
    add     x23, x19, x23
    ldr     x24, [x23, #0]           // пак
    ldr     x25, [x23, #8]           // длина пака
    add     x1, x24, x25             // конец данных
    ldr     x9, [x23, #16]           // курсор
    add     x2, x24, x9
    mov     x0, x24
    bl      pack_next_header
    add     x28, x28, #1
    ldr     x9, [x23, #24]
    cmp     x0, x9
    b.ne    .Ln_fail
    cbz     x0, .Ln_next             // отказ: больше полей не сверяем
    ldr     x9, [x23, #32]
    cmp     x1, x9
    b.ne    .Ln_fail
    ldr     x9, [x23, #40]
    cmp     x2, x9
    b.ne    .Ln_fail
    ldr     x9, [x23, #48]
    add     x9, x9, x24              // ожидаемый курсор
    cmp     x3, x9
    b.ne    .Ln_fail
    b       .Ln_next
.Ln_fail:
    add     x22, x22, #1
.Ln_next:
    add     x21, x21, #1
    b       .Ln_loop
.Ln_done:

    // --- pack_read_ofs ---
    adrp    x19, pr_ofs_tab
    add     x19, x19, :lo12:pr_ofs_tab
    adrp    x20, pr_ofs_count
    add     x20, x20, :lo12:pr_ofs_count
    ldr     x20, [x20]
    mov     x21, #0
.Lo_loop:
    cmp     x21, x20
    b.hs    .Lo_done
    mov     x9, #48
    mul     x23, x21, x9
    add     x23, x19, x23
    ldr     x24, [x23, #0]
    ldr     x25, [x23, #8]
    add     x1, x24, x25
    ldr     x9, [x23, #16]
    add     x2, x24, x9
    mov     x0, x24
    bl      pack_read_ofs
    add     x28, x28, #1
    ldr     x9, [x23, #24]
    cmp     x0, x9
    b.ne    .Lo_fail
    cbz     x0, .Lo_next
    ldr     x9, [x23, #32]
    cmp     x1, x9
    b.ne    .Lo_fail
    ldr     x9, [x23, #40]
    add     x9, x9, x24
    cmp     x2, x9
    b.ne    .Lo_fail
    b       .Lo_next
.Lo_fail:
    add     x22, x22, #1
.Lo_next:
    add     x21, x21, #1
    b       .Lo_loop
.Lo_done:

    // --- pack_read_ref_delta ---
    adrp    x19, pr_ref_tab
    add     x19, x19, :lo12:pr_ref_tab
    adrp    x20, pr_ref_count
    add     x20, x20, :lo12:pr_ref_count
    ldr     x20, [x20]
    mov     x21, #0
.Lr_loop:
    cmp     x21, x20
    b.hs    .Lr_done
    mov     x9, #48
    mul     x23, x21, x9
    add     x23, x19, x23
    ldr     x24, [x23, #0]
    ldr     x25, [x23, #8]
    add     x1, x24, x25
    ldr     x9, [x23, #16]
    add     x2, x24, x9
    mov     x0, x24
    bl      pack_read_ref_delta
    add     x28, x28, #1
    ldr     x9, [x23, #24]
    cmp     x0, x9
    b.ne    .Lr_fail
    cbz     x0, .Lr_next
    ldr     x9, [x23, #32]
    add     x9, x9, x24
    cmp     x1, x9
    b.ne    .Lr_fail
    ldr     x9, [x23, #40]
    add     x9, x9, x24
    cmp     x2, x9
    b.ne    .Lr_fail
    b       .Lr_next
.Lr_fail:
    add     x22, x22, #1
.Lr_next:
    add     x21, x21, #1
    b       .Lr_loop
.Lr_done:

    // --- pack_inflate_entry ---
    adrp    x19, pr_inf_tab
    add     x19, x19, :lo12:pr_inf_tab
    adrp    x20, pr_inf_count
    add     x20, x20, :lo12:pr_inf_count
    ldr     x20, [x20]
    mov     x21, #0
.Li_loop:
    cmp     x21, x20
    b.hs    .Li_done
    mov     x9, #72
    mul     x23, x21, x9
    add     x23, x19, x23
    ldr     x24, [x23, #0]           // пак
    ldr     x9, [x23, #16]           // граница записи
    add     x1, x24, x9
    ldr     x9, [x23, #24]           // курсор
    add     x2, x24, x9
    mov     x3, x26                  // буфер
    ldr     x4, [x23, #32]           // вместимость
    mov     x0, x24
    bl      pack_inflate_entry
    mov     x27, x1                  // первый байт за потоком
    add     x28, x28, #1
    ldr     x9, [x23, #40]
    cmp     x0, x9
    b.ne    .Li_fail
    cmp     x0, #0
    b.lt    .Li_next
    ldr     x9, [x23, #48]           // тело
    ldr     x10, [x23, #56]          // длина тела
    mov     x0, x26
    mov     x1, x9
    mov     x2, x10
    bl      .Lcmp
    cbz     w3, .Li_next
    b       .Li_fail2
.Li_fail2:
    add     x22, x22, #1
    b       .Li_next
.Li_fail:
    add     x22, x22, #1
    b       .Li_next
.Li_next:
    // указатель за потоком (только при успехе и если он задан)
    cmp     x0, #0
    b.lt    .Li_adv
    ldr     x9, [x23, #64]
    mov     x10, #NO_CHECK
    cmp     x9, x10
    b.eq    .Li_adv
    add     x9, x9, x24
    cmp     x27, x9
    b.eq    .Li_adv
    add     x22, x22, #1
.Li_adv:
    add     x21, x21, #1
    b       .Li_loop
.Li_done:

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
msg_pass:  .ascii "packread: PASS, случаев: "
    .set msg_pass_len, . - msg_pass
msg_fail:  .ascii "packread: FAIL, провалов: "
    .set msg_fail_len, . - msg_fail
msg_nl:    .ascii "\n"

    .section .bss
    .balign 8
pr_buf:
    .space 65536

    .section .note.GNU-stack,"",%progbits

    .include "build/vectors_packread.inc"
