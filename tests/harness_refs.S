// Харнесс слоя ссылок для AArch64: без libc, только write/exit.
// Векторы — build/vectors_refs.inc (шесть таблиц):
//   rf_nv_tab:   24 байта: имя, длина, ожидаемый ответ ref_name_valid;
//   rf_pl_tab:   40 байт: содержимое файла, длина, ожидаемый код,
//                 ожидаемые байты значения (20 байт SHA или имя цели), длина;
//   rf_sn_tab:   40 байт: имя, длина, флаг, смещение и длина компонента;
//   rf_np_tab:   32 байта: содержимое packed-refs, длина, число записей,
//                 таблица записей {смещение hex, смещение имени, длина};
//   rf_find_tab: 64 байта: содержимое, длина, имя, длина имени, ожидаемый код,
//                 смещения 40 hex и имени записи, длина имени;
//   rf_idx_tab:  48 байт: строка, длина, флаг, тип, смещение, размер.
// Код выхода = число провалов (0 — всё совпало).

    .include "tests/harness_util.inc"

    .text
    .global _start
_start:
    adrp    x26, rf_buf
    add     x26, x26, :lo12:rf_buf
    mov     x22, #0                  // провалы
    mov     x28, #0                  // сколько случаев прогнано

    // --- ref_name_valid ---
    adrp    x19, rf_nv_tab
    add     x19, x19, :lo12:rf_nv_tab
    adrp    x20, rf_nv_count
    add     x20, x20, :lo12:rf_nv_count
    ldr     x20, [x20]
    mov     x21, #0
.Lnv_loop:
    cmp     x21, x20
    b.hs    .Lnv_done
    mov     x9, #24
    mul     x23, x21, x9
    add     x23, x19, x23
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    bl      ref_name_valid
    add     x28, x28, #1
    ldr     x24, [x23, #16]
    cmp     x0, x24
    b.eq    .Lnv_next
    add     x22, x22, #1
.Lnv_next:
    add     x21, x21, #1
    b       .Lnv_loop
.Lnv_done:

    // --- ref_parse_loose ---
    adrp    x19, rf_pl_tab
    add     x19, x19, :lo12:rf_pl_tab
    adrp    x20, rf_pl_count
    add     x20, x20, :lo12:rf_pl_count
    ldr     x20, [x20]
    mov     x21, #0
.Lpl_loop:
    cmp     x21, x20
    b.hs    .Lpl_done
    mov     x9, #40
    mul     x23, x21, x9
    add     x23, x19, x23
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    mov     x2, x26
    bl      ref_parse_loose
    add     x28, x28, #1
    ldr     x24, [x23, #16]          // ожидаемый код
    cmp     x0, x24
    b.ne    .Lpl_fail
    cbz     x24, .Lpl_next           // не ссылка: значение не смотрим
    cmp     x24, #1
    b.ne    .Lpl_sym                 // символическая ссылка: x1 и x2
    // код 1: 20 байт лежат в нашем буфере, длины у функции в контракте нет
    mov     x0, x26
    ldr     x1, [x23, #24]
    mov     x2, #20
    bl      .Lcmp
    cbz     w3, .Lpl_next
    b       .Lpl_fail
.Lpl_sym:
    ldr     x24, [x23, #32]          // ожидаемая длина имени цели
    cmp     x2, x24
    b.ne    .Lpl_fail
    mov     x0, x1                   // указанное имя цели
    ldr     x1, [x23, #24]
    mov     x2, x24
    bl      .Lcmp
    cbz     w3, .Lpl_next
.Lpl_fail:
    add     x22, x22, #1
.Lpl_next:
    add     x21, x21, #1
    b       .Lpl_loop
.Lpl_done:

    // --- ref_short_name ---
    adrp    x19, rf_sn_tab
    add     x19, x19, :lo12:rf_sn_tab
    adrp    x20, rf_sn_count
    add     x20, x20, :lo12:rf_sn_count
    ldr     x20, [x20]
    mov     x21, #0
.Lsn_loop:
    cmp     x21, x20
    b.hs    .Lsn_done
    mov     x9, #40
    mul     x23, x21, x9
    add     x23, x19, x23
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    bl      ref_short_name
    add     x28, x28, #1
    ldr     x24, [x23, #16]          // ожидаемый флаг
    cbz     x24, .Lsn_bad_case
    cbz     x0, .Lsn_fail
    ldr     x24, [x23, #0]
    ldr     x25, [x23, #24]          // ожидаемое смещение
    add     x24, x24, x25
    cmp     x0, x24
    b.ne    .Lsn_fail
    ldr     x24, [x23, #32]
    cmp     x1, x24
    b.eq    .Lsn_next
    b       .Lsn_fail
.Lsn_bad_case:
    cbnz    x0, .Lsn_fail
    b       .Lsn_next
.Lsn_fail:
    add     x22, x22, #1
.Lsn_next:
    add     x21, x21, #1
    b       .Lsn_loop
.Lsn_done:

    // --- refs_next_packed ---
    adrp    x19, rf_np_tab
    add     x19, x19, :lo12:rf_np_tab
    adrp    x20, rf_np_count
    add     x20, x20, :lo12:rf_np_count
    ldr     x20, [x20]
    mov     x21, #0                  // номер файла
.Lnp_body:
    cmp     x21, x20
    b.hs    .Lnp_done
    lsl     x23, x21, #5             // 32 байта на запись
    add     x23, x19, x23
    ldr     x24, [x23, #0]           // содержимое
    ldr     x25, [x23, #16]          // сколько записей ждём
    ldr     x26, [x23, #24]          // таблица записей
    mov     x27, #0                  // курсор
    mov     x23, #0                  // номер записи
.Lnp_rec:
    cmp     x23, x25
    b.hs    .Lnp_end
    // длина файла лежит в записи таблицы по смещению +8
    lsl     x9, x21, #5
    add     x9, x19, x9
    mov     x0, x24
    ldr     x1, [x9, #8]
    mov     x2, x27
    bl      refs_next_packed
    add     x28, x28, #1
    cbz     x0, .Lnp_fail            // запись ожидалась, а её нет
    mov     x9, #24
    mul     x9, x23, x9
    add     x9, x26, x9              // запись ожидания
    ldr     x10, [x9, #0]            // смещение 40 hex
    add     x10, x24, x10
    cmp     x0, x10
    b.ne    .Lnp_fail
    ldr     x10, [x9, #8]            // смещение имени
    add     x10, x24, x10
    cmp     x1, x10
    b.ne    .Lnp_fail
    ldr     x10, [x9, #16]           // длина имени
    cmp     x2, x10
    b.ne    .Lnp_fail
    mov     x27, x3                  // курсор следующего вызова
    add     x23, x23, #1
    b       .Lnp_rec
.Lnp_end:
    // записей больше нет: следующий вызов обязан вернуть 0
    lsl     x9, x21, #5
    add     x9, x19, x9
    mov     x0, x24
    ldr     x1, [x9, #8]
    mov     x2, x27
    bl      refs_next_packed
    add     x28, x28, #1
    cbz     x0, .Lnp_next
.Lnp_fail:
    add     x22, x22, #1
.Lnp_next:
    adrp    x26, rf_buf
    add     x26, x26, :lo12:rf_buf
    add     x21, x21, #1
    b       .Lnp_body
.Lnp_done:

    // --- refs_find_packed ---
    adrp    x19, rf_find_tab
    add     x19, x19, :lo12:rf_find_tab
    adrp    x20, rf_find_count
    add     x20, x20, :lo12:rf_find_count
    ldr     x20, [x20]
    adrp    x25, rf_query
    add     x25, x25, :lo12:rf_query
    adrp    x26, rf_result
    add     x26, x26, :lo12:rf_result
    mov     x21, #0
.Lfp_loop:
    cmp     x21, x20
    b.hs    .Lfp_done
    lsl     x23, x21, #6             // 64 байта на запись
    add     x23, x19, x23
    ldr     x9, [x23, #0]
    str     x9, [x25, #0]            // содержимое
    ldr     x9, [x23, #8]
    str     x9, [x25, #8]            // длина
    ldr     x9, [x23, #16]
    str     x9, [x25, #16]           // имя
    ldr     x9, [x23, #24]
    str     x9, [x25, #24]           // длина имени
    str     x26, [x25, #32]          // адрес результата
    mov     x0, x25
    bl      refs_find_packed
    add     x28, x28, #1
    ldr     x24, [x23, #32]          // ожидаемый код
    cmp     x0, x24
    b.ne    .Lfp_fail
    cmp     x24, #1
    b.ne    .Lfp_next
    ldr     x9, [x23, #0]            // содержимое
    ldr     x10, [x23, #40]          // смещение 40 hex
    add     x10, x9, x10
    ldr     x11, [x26, #0]
    cmp     x11, x10
    b.ne    .Lfp_fail
    ldr     x10, [x23, #48]          // смещение имени
    add     x10, x9, x10
    ldr     x11, [x26, #8]
    cmp     x11, x10
    b.ne    .Lfp_fail
    ldr     x10, [x23, #56]          // длина имени
    ldr     x11, [x26, #16]
    cmp     x11, x10
    b.eq    .Lfp_next
.Lfp_fail:
    add     x22, x22, #1
.Lfp_next:
    add     x21, x21, #1
    b       .Lfp_loop
.Lfp_done:

    // --- odb_idx_parse_line ---
    adrp    x19, rf_idx_tab
    add     x19, x19, :lo12:rf_idx_tab
    adrp    x20, rf_idx_count
    add     x20, x20, :lo12:rf_idx_count
    ldr     x20, [x20]
    mov     x21, #0
.Lix_loop:
    cmp     x21, x20
    b.hs    .Lix_done
    mov     x9, #48
    mul     x23, x21, x9
    add     x23, x19, x23
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    add     x1, x0, x1               // конец данных
    bl      odb_idx_parse_line
    add     x28, x28, #1
    ldr     x24, [x23, #16]          // ожидаемый флаг
    cbz     x24, .Lix_bad_case
    cbz     x0, .Lix_fail
    ldr     x24, [x23, #24]
    cmp     x1, x24
    b.ne    .Lix_fail
    ldr     x24, [x23, #32]
    cmp     x2, x24
    b.ne    .Lix_fail
    ldr     x24, [x23, #40]
    cmp     x3, x24
    b.eq    .Lix_next
    b       .Lix_fail
.Lix_bad_case:
    cbnz    x0, .Lix_fail
    b       .Lix_next
.Lix_fail:
    add     x22, x22, #1
.Lix_next:
    add     x21, x21, #1
    b       .Lix_loop
.Lix_done:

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
msg_pass:  .ascii "refs: PASS, случаев: "
    .set msg_pass_len, . - msg_pass
msg_fail:  .ascii "refs: FAIL, провалов: "
    .set msg_fail_len, . - msg_fail
msg_nl:    .ascii "\n"

    .section .bss
    .balign 8
rf_buf:
    .space 128
rf_query:
    .space 40
rf_result:
    .space 24

    .section .note.GNU-stack,"",%progbits

    .include "build/vectors_refs.inc"