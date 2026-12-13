// Харнесс модуля odbio для AArch64: без libc, только write/exit.
// Векторы — build/vectors_odbio.inc. Таблицы:
//   ob_open_tab (24): индекс, длина, ожидаемое число корректных строк;
//   ob_get_tab  (72): индекс, длина, 40 hex, callback, контекст (блок тел),
//                     вместимость, ожидаемый код, ожидаемое тело, его длина;
//   ob_sha_tab  (48): тип, тело, длина, ожидаемый флаг, ожидаемый SHA, длина;
//   ob_put_tab  (72): тип, тело, длина, адрес текущей длины bin (0 — нет),
//                     ожидаемый код, ожидаемая строка индекса, её длина,
//                     ожидаемое записанное тело, его длина.
// Потребитель векторов (этот файл и оба дифференциальных драйвера) обязан
// определить: od_cb (чтение: x0 = контекст, x1 = смещение, x2 = буфер,
// x3 = длина -> x0 = прочитано), od_cb_bad (всегда -1), od_cb_put (запись:
// x0 = контекст {база bin, длина}, x1 = данные, x2 = длина -> прежняя длина),
// od_cb_line (строка: x0 = контекст, x1 = строка, x2 = длина -> 0) и буферы
// od_put_ctx (16), od_put_len (8), od_put_bin (4096), od_put_idx (512).
// Перед каждым случаем odb_put потребитель обнуляет od_put_ctx (база = od_put_bin,
// длина = 0), od_put_len и od_put_idx.
//
// Код выхода = число провалов (0 — всё совпало).

    .include "tests/harness_util.inc"

    .text
    .global _start
_start:
    mov     x22, #0                  // провалы
    mov     x28, #0                  // сколько случаев прогнано

    // --- odb_open ---
    adrp    x19, ob_open_tab
    add     x19, x19, :lo12:ob_open_tab
    adrp    x20, ob_open_count
    add     x20, x20, :lo12:ob_open_count
    ldr     x20, [x20]
    mov     x21, #0
.Lop_loop:
    cmp     x21, x20
    b.hs    .Lop_done
    mov     x9, #24
    mul     x23, x21, x9
    add     x23, x19, x23
    sub     sp, sp, #16
    ldr     x9, [x23, #0]
    str     x9, [sp, #0]
    ldr     x9, [x23, #8]
    str     x9, [sp, #8]
    mov     x0, sp
    bl      odb_open
    add     sp, sp, #16
    add     x28, x28, #1
    ldr     x9, [x23, #16]
    cmp     x0, x9
    b.eq    .Lop_next
    add     x22, x22, #1
.Lop_next:
    add     x21, x21, #1
    b       .Lop_loop
.Lop_done:

    // --- odb_get ---
    adrp    x19, ob_get_tab
    add     x19, x19, :lo12:ob_get_tab
    adrp    x20, ob_get_count
    add     x20, x20, :lo12:ob_get_count
    ldr     x20, [x20]
    mov     x21, #0
.Lget_loop:
    cmp     x21, x20
    b.hs    .Lget_done
    mov     x9, #72
    mul     x23, x21, x9
    add     x23, x19, x23
    adrp    x24, od_gbuf
    add     x24, x24, :lo12:od_gbuf
    sub     sp, sp, #64
    ldr     x9, [x23, #0]
    str     x9, [sp, #0]
    ldr     x9, [x23, #8]
    str     x9, [sp, #8]
    ldr     x9, [x23, #16]
    str     x9, [sp, #16]
    ldr     x9, [x23, #24]
    str     x9, [sp, #24]
    ldr     x9, [x23, #32]
    str     x9, [sp, #32]
    str     x24, [sp, #40]
    ldr     x9, [x23, #40]
    str     x9, [sp, #48]
    mov     x0, sp
    bl      odb_get
    add     sp, sp, #64
    add     x28, x28, #1
    ldr     x9, [x23, #48]
    cmp     x0, x9
    b.ne    .Lget_fail
    cmp     x0, #0
    b.le    .Lget_next
    mov     x0, x24
    ldr     x1, [x23, #56]
    ldr     x2, [x23, #64]
    bl      .Lcmp
    cbnz    w3, .Lget_fail
    b       .Lget_next
.Lget_fail:
    add     x22, x22, #1
.Lget_next:
    add     x21, x21, #1
    b       .Lget_loop
.Lget_done:

    // --- object_sha ---
    adrp    x19, ob_sha_tab
    add     x19, x19, :lo12:ob_sha_tab
    adrp    x20, ob_sha_count
    add     x20, x20, :lo12:ob_sha_count
    ldr     x20, [x20]
    mov     x21, #0
.Lsha_loop:
    cmp     x21, x20
    b.hs    .Lsha_done
    mov     x9, #48
    mul     x23, x21, x9
    add     x23, x19, x23
    adrp    x24, od_b20
    add     x24, x24, :lo12:od_b20
    sub     sp, sp, #32
    ldr     w9, [x23, #0]
    str     x9, [sp, #0]
    ldr     x9, [x23, #8]
    str     x9, [sp, #8]
    ldr     x9, [x23, #16]
    str     x9, [sp, #16]
    str     x24, [sp, #24]
    mov     x0, sp
    bl      object_sha
    add     sp, sp, #32
    add     x28, x28, #1
    ldr     x9, [x23, #24]
    cmp     x0, x9
    b.ne    .Lsha_fail
    cbz     x0, .Lsha_next
    mov     x0, x24
    ldr     x1, [x23, #32]
    ldr     x2, [x23, #40]
    bl      .Lcmp
    cbnz    w3, .Lsha_fail
    b       .Lsha_next
.Lsha_fail:
    add     x22, x22, #1
.Lsha_next:
    add     x21, x21, #1
    b       .Lsha_loop
.Lsha_done:

    // --- odb_put ---
    adrp    x19, ob_put_tab
    add     x19, x19, :lo12:ob_put_tab
    adrp    x20, ob_put_count
    add     x20, x20, :lo12:ob_put_count
    ldr     x20, [x20]
    mov     x21, #0
.Lput_loop:
    cmp     x21, x20
    b.hs    .Lput_done
    mov     x9, #72
    mul     x23, x21, x9
    add     x23, x19, x23
    // сброс контекста записи
    adrp    x9, od_put_ctx
    add     x9, x9, :lo12:od_put_ctx
    adrp    x10, od_put_bin
    add     x10, x10, :lo12:od_put_bin
    str     x10, [x9, #0]
    str     xzr, [x9, #8]
    adrp    x10, od_put_len
    add     x10, x10, :lo12:od_put_len
    str     xzr, [x10]
    adrp    x10, od_put_idx
    add     x10, x10, :lo12:od_put_idx
    str     xzr, [x10]
    sub     sp, sp, #80
    ldr     w9, [x23, #0]
    str     x9, [sp, #0]
    ldr     x9, [x23, #8]
    str     x9, [sp, #8]
    ldr     x9, [x23, #16]
    str     x9, [sp, #16]
    adrp    x9, od_cb_put
    add     x9, x9, :lo12:od_cb_put
    str     x9, [sp, #24]
    adrp    x9, od_put_ctx
    add     x9, x9, :lo12:od_put_ctx
    str     x9, [sp, #32]
    adrp    x9, od_cb_line
    add     x9, x9, :lo12:od_cb_line
    str     x9, [sp, #40]
    adrp    x9, od_line
    add     x9, x9, :lo12:od_line
    str     x9, [sp, #48]
    ldr     x9, [x23, #24]
    str     x9, [sp, #56]
    mov     x0, sp
    bl      odb_put
    add     sp, sp, #80
    add     x28, x28, #1
    ldr     x9, [x23, #32]
    cmp     x0, x9
    b.ne    .Lput_fail
    cmp     x0, #1
    b.ne    .Lput_next
    // строка индекса
    adrp    x0, od_line
    add     x0, x0, :lo12:od_line
    ldr     x1, [x23, #40]
    ldr     x2, [x23, #48]
    bl      .Lcmp
    cbnz    w3, .Lput_fail
    // записанное тело
    adrp    x0, od_put_bin
    add     x0, x0, :lo12:od_put_bin
    ldr     x1, [x23, #56]
    ldr     x2, [x23, #64]
    bl      .Lcmp
    cbnz    w3, .Lput_fail
    b       .Lput_next
.Lput_fail:
    add     x22, x22, #1
.Lput_next:
    add     x21, x21, #1
    b       .Lput_loop
.Lput_done:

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

// od_cb: чтение тела. x0 = контекст (блок тел), x1 = смещение, x2 = буфер,
// x3 = длина -> x0 = сколько скопировано.
od_cb:
    mov     x9, #0
.Lcb_loop:
    cmp     x9, x3
    b.hs    .Lcb_done
    add     x10, x1, x9
    ldrb    w11, [x0, x10]
    strb    w11, [x2, x9]
    add     x9, x9, #1
    b       .Lcb_loop
.Lcb_done:
    mov     x0, x3
    ret

// od_cb_bad: отказ чтения.
od_cb_bad:
    mov     x0, #-1
    ret

// od_cb_put: дописать тело в bin. x0 = контекст {база, длина}, x1 = данные,
// x2 = длина -> x0 = прежняя длина (смещение записи).
od_cb_put:
    ldr     x9, [x0]                 // база bin
    ldr     x10, [x0, #8]            // текущая длина
    mov     x11, x10                 // прежняя длина — это смещение
    mov     x12, #0
.Lcp_loop:
    cmp     x12, x2
    b.hs    .Lcp_done
    ldrb    w13, [x1, x12]
    add     x14, x9, x10
    strb    w13, [x14, x12]
    add     x12, x12, #1
    b       .Lcp_loop
.Lcp_done:
    add     x10, x10, x2
    str     x10, [x0, #8]
    mov     x0, x11
    ret

// od_cb_line: дописать строку индекса. x0 = контекст (не используется),
// x1 = строка, x2 = длина -> x0 = 0.
od_cb_line:
    adrp    x9, od_put_idx
    add     x9, x9, :lo12:od_put_idx
    ldr     x10, [x9]                // текущая длина
    mov     x11, #0
.Lcl_loop:
    cmp     x11, x2
    b.hs    .Lcl_done
    ldrb    w12, [x1, x11]
    add     x13, x9, #8
    add     x13, x13, x10
    strb    w12, [x13, x11]
    add     x11, x11, #1
    b       .Lcl_loop
.Lcl_done:
    add     x10, x10, x2
    str     x10, [x9]
    mov     x0, #0
    ret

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
msg_pass:  .ascii "odbio: PASS, случаев: "
    .set msg_pass_len, . - msg_pass
msg_fail:  .ascii "odbio: FAIL, провалов: "
    .set msg_fail_len, . - msg_fail
msg_nl:    .ascii "\n"

    .section .bss
    .balign 8
od_b20:
    .space 20
od_gbuf:
    .space 65536
od_line:
    .space 256
od_put_ctx:
    .space 16
od_put_len:
    .space 8
od_put_bin:
    .space 65536
od_put_idx:
    .space 4096

    .section .note.GNU-stack,"",%progbits

    .include "build/vectors_odbio.inc"
