// Харнесс хеш-таблицы .idx для AArch64: без libc, только write/exit.
// Векторы — build/vectors_idxhash.inc:
//   ix_slot_tab: 24 байта: 16 hex, ожидаемое число гнезда;
//   ix_line_tab: 32 байта: данные, длина, начало строки, ожидаемый конец;
//   ix_fix_tab:  88 байт: индекс для сборки, его длина, индекс для поиска,
//                его длина, число бит n, ожидаемый код сборки, таблица
//                запросов поиска, их число, таблица запросов чтения, их
//                число, буфер тела;
//   запрос поиска (48 байт): 40 hex, ожидаемый код, тип, смещение, размер;
//   запрос чтения (48 байт): 40 hex, ожидаемый код, вместимость, номер
//                callback, ожидаемая длина, ожидаемое смещение в теле.
// Callback чтения — три варианта: копирование из тела, отказ и короткое
// чтение; номер берётся из запроса. Код выхода = число провалов.

    .include "tests/harness_util.inc"

    .text
    .global _start
_start:
    mov     x22, #0                  // провалы
    mov     x28, #0                  // сколько случаев прогнано

    // --- idxhash_slot ---
    adrp    x19, ix_slot_tab
    add     x19, x19, :lo12:ix_slot_tab
    adrp    x20, ix_slot_count
    add     x20, x20, :lo12:ix_slot_count
    ldr     x20, [x20]
    mov     x21, #0
.Lsl_loop:
    cmp     x21, x20
    b.hs    .Lsl_done
    mov     x9, #24
    mul     x23, x21, x9
    add     x23, x19, x23
    ldr     x0, [x23, #0]
    bl      idxhash_slot
    add     x28, x28, #1
    ldr     x24, [x23, #8]
    cmp     x0, x24
    b.eq    .Lsl_next
    add     x22, x22, #1
.Lsl_next:
    add     x21, x21, #1
    b       .Lsl_loop
.Lsl_done:

    // --- idx_line_end ---
    adrp    x19, ix_line_tab
    add     x19, x19, :lo12:ix_line_tab
    adrp    x20, ix_line_count
    add     x20, x20, :lo12:ix_line_count
    ldr     x20, [x20]
    mov     x21, #0
.Lle_loop:
    cmp     x21, x20
    b.hs    .Lle_done
    lsl     x23, x21, #5
    add     x23, x19, x23
    ldr     x24, [x23, #0]           // данные
    ldr     x9, [x23, #8]
    add     x1, x24, x9              // конец данных
    ldr     x9, [x23, #16]
    add     x0, x24, x9              // начало строки
    bl      idx_line_end
    add     x28, x28, #1
    ldr     x9, [x23, #24]
    add     x9, x24, x9
    cmp     x0, x9
    b.eq    .Lle_next
    add     x22, x22, #1
.Lle_next:
    add     x21, x21, #1
    b       .Lle_loop
.Lle_done:

    // --- сборка таблицы, поиск и чтение по фикстурам ---
    adrp    x19, ix_fix_tab
    add     x19, x19, :lo12:ix_fix_tab
    adrp    x20, ix_fix_count
    add     x20, x20, :lo12:ix_fix_count
    ldr     x20, [x20]
    mov     x21, #0                  // номер фикстуры
.Lfx_body:
    cmp     x21, x20
    b.hs    .Lfx_done
    mov     x9, #88
    mul     x23, x21, x9
    add     x23, x19, x23            // запись фикстуры
    // запрос odb_idx_hash_build: {idx, длина, таблица, число бит}
    adrp    x25, ix_table
    add     x25, x25, :lo12:ix_table
    adrp    x26, ix_build_req
    add     x26, x26, :lo12:ix_build_req
    ldr     x9, [x23, #0]
    str     x9, [x26, #0]
    ldr     x9, [x23, #8]
    str     x9, [x26, #8]
    str     x25, [x26, #16]
    ldr     x9, [x23, #32]
    str     x9, [x26, #24]
    mov     x0, x26
    bl      odb_idx_hash_build
    add     x28, x28, #1
    ldr     x24, [x23, #40]          // ожидаемый код сборки
    cmp     x0, x24
    b.eq    .Lfx_built
    add     x22, x22, #1
.Lfx_built:
    // при отказе сборки запросы к таблице не имеют смысла
    cmp     x24, #0
    b.lt    .Lfx_next

    // --- поиск по таблице ---
    ldr     x24, [x23, #56]          // сколько запросов поиска
    ldr     x25, [x23, #48]          // таблица запросов поиска
    mov     x26, #0
.Lfx_find:
    cmp     x26, x24
    b.hs    .Lfx_find_done
    mov     x9, #48
    mul     x9, x26, x9
    add     x9, x25, x9              // запрос поиска
    adrp    x27, ix_find_req
    add     x27, x27, :lo12:ix_find_req
    ldr     x10, [x23, #16]          // индекс для поиска
    str     x10, [x27, #0]
    ldr     x10, [x23, #24]
    str     x10, [x27, #8]
    adrp    x10, ix_table
    add     x10, x10, :lo12:ix_table
    str     x10, [x27, #16]
    ldr     x10, [x23, #32]
    str     x10, [x27, #24]
    ldr     x10, [x9, #0]
    str     x10, [x27, #32]
    mov     x0, x27
    bl      odb_idx_hash_find
    add     x28, x28, #1
    // x9 — вызываемый регистр, ядро его портит: указатель на запрос считаем снова
    mov     x9, #48
    mul     x9, x26, x9
    add     x9, x25, x9
    ldr     x10, [x9, #8]            // ожидаемый код
    cmp     x0, x10
    b.ne    .Lfx_find_fail
    cmp     x10, #1
    b.ne    .Lfx_find_next
    ldr     x10, [x9, #16]
    cmp     x1, x10
    b.ne    .Lfx_find_fail
    ldr     x10, [x9, #24]
    cmp     x2, x10
    b.ne    .Lfx_find_fail
    ldr     x10, [x9, #32]
    cmp     x3, x10
    b.eq    .Lfx_find_next
.Lfx_find_fail:
    add     x22, x22, #1
.Lfx_find_next:
    add     x26, x26, #1
    b       .Lfx_find
.Lfx_find_done:

    // --- чтение объекта через таблицу ---
    ldr     x24, [x23, #72]          // сколько запросов чтения
    ldr     x25, [x23, #64]          // таблица запросов чтения
    mov     x26, #0
.Lfx_get:
    cmp     x26, x24
    b.hs    .Lfx_get_done
    mov     x9, #48
    mul     x9, x26, x9
    add     x9, x25, x9              // запрос чтения
    adrp    x27, ix_get_req
    add     x27, x27, :lo12:ix_get_req
    ldr     x10, [x23, #16]
    str     x10, [x27, #0]           // idx
    ldr     x10, [x23, #24]
    str     x10, [x27, #8]           // его длина
    ldr     x10, [x9, #0]
    str     x10, [x27, #16]          // 40 hex
    ldr     x10, [x9, #24]           // номер callback
    adrp    x11, ix_cb_tab
    add     x11, x11, :lo12:ix_cb_tab
    ldr     x10, [x11, x10, lsl #3]
    str     x10, [x27, #24]
    ldr     x10, [x23, #80]
    str     x10, [x27, #32]          // контекст: тело
    adrp    x10, ix_out_buf
    add     x10, x10, :lo12:ix_out_buf
    str     x10, [x27, #40]          // буфер
    ldr     x10, [x9, #16]
    str     x10, [x27, #48]          // вместимость
    adrp    x10, ix_table
    add     x10, x10, :lo12:ix_table
    str     x10, [x27, #56]          // таблица
    ldr     x10, [x23, #32]
    str     x10, [x27, #64]          // число бит n
    mov     x0, x27
    bl      odb_get_hashed
    add     x28, x28, #1
    // x9 — вызываемый регистр: указатель на запрос считаем снова
    mov     x9, #48
    mul     x9, x26, x9
    add     x9, x25, x9
    ldr     x10, [x9, #8]            // ожидаемый код
    cmp     x0, x10
    b.ne    .Lfx_get_fail
    cbz     x10, .Lfx_get_next       // пустое тело: сравнивать нечего
    b.lt    .Lfx_get_next
    // тело скопировано: сверяем байты с телом по ожидаемому смещению
    ldr     x10, [x9, #40]           // ожидаемое смещение в теле
    ldr     x11, [x23, #80]
    add     x1, x11, x10
    adrp    x0, ix_out_buf
    add     x0, x0, :lo12:ix_out_buf
    ldr     x2, [x9, #32]            // ожидаемая длина
    bl      .Lcmp
    cbz     w3, .Lfx_get_next
.Lfx_get_fail:
    add     x22, x22, #1
.Lfx_get_next:
    add     x26, x26, #1
    b       .Lfx_get
.Lfx_get_done:
.Lfx_next:
    add     x21, x21, #1
    b       .Lfx_body
.Lfx_done:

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

// Callback чтения тела: x0 = контекст (тело), x1 = смещение, x2 = буфер,
// x3 = длина → x0 = сколько скопировано.
.Lcb_copy:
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
// .Lcb_fail: отказ чтения.
.Lcb_fail:
    mov     x0, #-1
    ret
// .Lcb_short: дочитано меньше, чем просили.
.Lcb_short:
    sub     x0, x3, #1
    ret

// .Lcmp: x0 = фактические байты, x1 = ожидаемые, x2 = длина → w3 = 0/1.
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
msg_pass:  .ascii "idxhash: PASS, случаев: "
    .set msg_pass_len, . - msg_pass
msg_fail:  .ascii "idxhash: FAIL, провалов: "
    .set msg_fail_len, . - msg_fail
msg_nl:    .ascii "\n"
    .align 3
ix_cb_tab:
    .quad .Lcb_copy, .Lcb_fail, .Lcb_short

    .section .bss
    .balign 8
ix_table:     .space 2048            // таблица гнёзд: до 2^8 записей
ix_build_req: .space 32
ix_find_req:  .space 40
ix_get_req:   .space 72
ix_out_buf:   .space 1024

    .section .note.GNU-stack,"",%progbits

    .include "build/vectors_idxhash.inc"
