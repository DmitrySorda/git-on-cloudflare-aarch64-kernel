// Харнесс модуля history для AArch64: без libc, только write/exit.
// Векторы — build/vectors_history.inc. Таблицы:
//   hi_cnp_tab  (48): тело, длина, курсор, ожидаемый флаг, смещение 40 hex,
//                     ожидаемый курсор (смещение в теле);
//   hi_cct_tab  (24): тело, длина, ожидаемые секунды (-1 — нет);
//   hi_it_tab   (64): тело, длина, слово, длина слова, флаг, секунды,
//                     смещение пояса, был ли пояс;
//   hi_ic_tab   (56): секунды, пояс, был ли пояс, вид, ожидаемый код,
//                     ожидаемый текст, его длина;
//   hi_seen_tab (24): число ключей, ключи (20 байт), ожидаемые коды (8 байт);
//   hi_pq_tab   (56): сколько класть, записи (28 байт: время + SHA), сколько
//                     снимать, ожидаемые снятые, коды, ещё коды, запас;
//   hi_walk_tab (56): коммитов, записи коммитов (56 байт: SHA 20, время,
//                     родителей, два предка), советов, их индексы, ожиданий,
//                     их индексы, 1 — как --no-merges.
//
// Потребитель векторов (этот файл и оба дифференциальных драйвера) обязан
// определить od_htbl (2048 = таблица «уже видели» на 256 гнёзд), od_queue
// (1808 = заголовок очереди и 64 записи по 28 байт), od_tbuf (8), od_sbuf (24),
// od_htbl (6144 = 2^8 записей по 24 байта), od_queue (1808), od_tbuf (8),
// od_sbuf (24), od_ibuf (256), od_ires (24) и перед фазами «уже видели»/очереди обнулять
// таблицу (2048 байт) и заголовок очереди ({64, 0}).
//
// Код выхода = число провалов (0 — всё совпало).

    .include "tests/harness_util.inc"

    .text
    .global _start
_start:
    mov     x22, #0                  // провалы
    mov     x28, #0                  // сколько проверок прогнано

    // --- commit_next_parent ---
    adrp    x19, hi_cnp_tab
    add     x19, x19, :lo12:hi_cnp_tab
    adrp    x20, hi_cnp_count
    add     x20, x20, :lo12:hi_cnp_count
    ldr     x20, [x20]
    mov     x21, #0
.Lcnp_loop:
    cmp     x21, x20
    b.hs    .Lcnp_done
    mov     x9, #48
    mul     x23, x21, x9
    add     x23, x19, x23
    ldr     x24, [x23, #0]           // тело
    ldr     x1, [x23, #8]
    ldr     x9, [x23, #16]           // курсор (смещение; 0 — сначала)
    mov     x2, x9
.Lcnp_call:
    mov     x0, x24
    bl      commit_next_parent
    mov     x25, x1                  // курсор
    add     x28, x28, #1
    ldr     x9, [x23, #24]
    cbz     x9, .Lcnp_none
    ldr     x10, [x23, #32]
    add     x10, x10, x24
    cmp     x0, x10
    b.ne    .Lcnp_fail
    b       .Lcnp_chk_cursor
.Lcnp_none:
    cbnz    x0, .Lcnp_fail
.Lcnp_chk_cursor:
    ldr     x10, [x23, #40]
    cmp     x25, x10
    b.eq    .Lcnp_next
.Lcnp_fail:
    add     x22, x22, #1
.Lcnp_next:
    add     x21, x21, #1
    b       .Lcnp_loop
.Lcnp_done:

    // --- commit_committer_time ---
    adrp    x19, hi_cct_tab
    add     x19, x19, :lo12:hi_cct_tab
    adrp    x20, hi_cct_count
    add     x20, x20, :lo12:hi_cct_count
    ldr     x20, [x20]
    mov     x21, #0
.Lcct_loop:
    cmp     x21, x20
    b.hs    .Lcct_done
    mov     x9, #24
    mul     x23, x21, x9
    add     x23, x19, x23
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    bl      commit_committer_time
    add     x28, x28, #1
    ldr     x9, [x23, #16]
    cmp     x0, x9
    b.eq    .Lcct_next
    add     x22, x22, #1
.Lcct_next:
    add     x21, x21, #1
    b       .Lcct_loop
.Lcct_done:

    // --- ident_time ---
    adrp    x19, hi_it_tab
    add     x19, x19, :lo12:hi_it_tab
    adrp    x20, hi_it_count
    add     x20, x20, :lo12:hi_it_count
    ldr     x20, [x20]
    mov     x21, #0
.Lit_loop:
    cmp     x21, x20
    b.hs    .Lit_done
    mov     x9, #64
    mul     x23, x21, x9
    add     x23, x19, x23
    adrp    x24, od_ires
    add     x24, x24, :lo12:od_ires
    str     xzr, [x24]
    str     xzr, [x24, #8]
    str     xzr, [x24, #16]
    sub     sp, sp, #48
    ldr     x9, [x23, #0]
    str     x9, [sp, #0]
    ldr     x9, [x23, #8]
    str     x9, [sp, #8]
    ldr     x9, [x23, #16]
    str     x9, [sp, #16]
    ldr     x9, [x23, #24]
    str     x9, [sp, #24]
    str     x24, [sp, #32]
    mov     x0, sp
    bl      ident_time
    add     sp, sp, #48
    add     x28, x28, #1
    ldr     x9, [x23, #32]
    cmp     x0, x9
    b.ne    .Lit_fail
    ldr     x9, [x23, #40]
    ldr     x10, [x24]
    cmp     x10, x9
    b.ne    .Lit_fail
    ldr     x9, [x23, #48]
    ldr     x10, [x24, #8]
    cmp     x10, x9
    b.ne    .Lit_fail
    ldr     x9, [x23, #56]
    ldr     x10, [x24, #16]
    cmp     x10, x9
    b.eq    .Lit_next
.Lit_fail:
    add     x22, x22, #1
.Lit_next:
    add     x21, x21, #1
    b       .Lit_loop
.Lit_done:

    // --- ident_calendar ---
    adrp    x19, hi_ic_tab
    add     x19, x19, :lo12:hi_ic_tab
    adrp    x20, hi_ic_count
    add     x20, x20, :lo12:hi_ic_count
    ldr     x20, [x20]
    mov     x21, #0
.Lic_loop:
    cmp     x21, x20
    b.hs    .Lic_done
    mov     x9, #56
    mul     x23, x21, x9
    add     x23, x19, x23
    adrp    x24, od_ibuf
    add     x24, x24, :lo12:od_ibuf
    sub     sp, sp, #48
    ldr     x9, [x23, #0]
    str     x9, [sp, #0]
    ldr     x9, [x23, #8]
    str     x9, [sp, #8]
    ldr     x9, [x23, #16]
    str     x9, [sp, #16]
    str     x24, [sp, #24]
    mov     x9, #256
    str     x9, [sp, #32]
    ldr     x9, [x23, #24]
    str     x9, [sp, #40]
    mov     x0, sp
    bl      ident_calendar
    add     sp, sp, #48
    add     x28, x28, #1
    ldr     x9, [x23, #32]
    cmp     x0, x9
    b.ne    .Lic_fail
    cmp     x0, #0
    b.lt    .Lic_next
    mov     x0, x24
    ldr     x1, [x23, #40]
    ldr     x2, [x23, #48]
    bl      .Lcmp
    cbnz    w3, .Lic_fail
    b       .Lic_next
.Lic_fail:
    add     x22, x22, #1
.Lic_next:
    add     x21, x21, #1
    b       .Lic_loop
.Lic_done:

    // --- hist_seen ---
    adrp    x19, hi_seen_tab
    add     x19, x19, :lo12:hi_seen_tab
    adrp    x20, hi_seen_count
    add     x20, x20, :lo12:hi_seen_count
    ldr     x20, [x20]
    mov     x21, #0
.Lseen_loop:
    cmp     x21, x20
    b.hs    .Lseen_done
    mov     x9, #24
    mul     x23, x21, x9
    add     x23, x19, x23
    bl      .Lreset
    ldr     x24, [x23, #0]           // число ключей
    ldr     x25, [x23, #8]           // ключи
    ldr     x26, [x23, #16]          // коды
    mov     x27, #0
.Lseen_keys:
    cmp     x27, x24
    b.hs    .Lseen_next
    mov     x9, #20
    mul     x10, x27, x9
    add     x2, x10, x25
    adrp    x0, od_htbl
    add     x0, x0, :lo12:od_htbl
    mov     x1, #8
    bl      .Lmkreq
    bl      hist_seen
    add     x28, x28, #1
    ldr     x9, [x26, x27, lsl #3]
    cmp     x0, x9
    b.eq    .Lseen_ok
    add     x22, x22, #1
.Lseen_ok:
    add     x27, x27, #1
    b       .Lseen_keys
.Lseen_next:
    add     x21, x21, #1
    b       .Lseen_loop
.Lseen_done:

    // --- hist_pq_push / hist_pq_pop ---
    adrp    x19, hi_pq_tab
    add     x19, x19, :lo12:hi_pq_tab
    adrp    x20, hi_pq_count
    add     x20, x20, :lo12:hi_pq_count
    ldr     x20, [x20]
    mov     x21, #0
.Lpq_loop:
    cmp     x21, x20
    b.hs    .Lpq_done
    mov     x9, #56
    mul     x23, x21, x9
    add     x23, x19, x23
    bl      .Lreset
    ldr     x24, [x23, #0]           // сколько класть
    ldr     x25, [x23, #8]           // записи
    ldr     x26, [x23, #40]          // коды постановки
    mov     x27, #0
.Lpq_push:
    cmp     x27, x24
    b.hs    .Lpq_pops
    mov     x9, #28
    mul     x10, x27, x9
    add     x10, x10, x25
    ldr     x1, [x10]            // время
    add     x2, x10, #8          // SHA записи
    adrp    x0, od_queue
    add     x0, x0, :lo12:od_queue
    bl      .Lmkreq
    bl      hist_pq_push
    add     x28, x28, #1
    ldr     x9, [x26, x27, lsl #3]
    cmp     x0, x9
    b.eq    .Lpq_push_ok
    add     x22, x22, #1
.Lpq_push_ok:
    add     x27, x27, #1
    b       .Lpq_push
.Lpq_pops:
    ldr     x24, [x23, #16]          // сколько снимать
    ldr     x25, [x23, #24]          // ожидаемые снятые
    mov     x27, #0
.Lpq_pop:
    cmp     x27, x24
    b.hs    .Lpq_next
    sub     sp, sp, #32
    adrp    x9, od_queue
    add     x9, x9, :lo12:od_queue
    str     x9, [sp, #0]
    adrp    x9, od_tbuf
    add     x9, x9, :lo12:od_tbuf
    str     x9, [sp, #8]
    adrp    x9, od_sbuf
    add     x9, x9, :lo12:od_sbuf
    str     x9, [sp, #16]
    mov     x0, sp
    bl      hist_pq_pop
    add     sp, sp, #32
    add     x28, x28, #1
    cmp     x0, #1
    b.ne    .Lpq_pop_fail
    mov     x9, #28
    mul     x10, x27, x9
    add     x10, x10, x25
    adrp    x11, od_tbuf
    add     x11, x11, :lo12:od_tbuf
    ldr     x12, [x10]
    ldr     x13, [x11]
    cmp     x12, x13
    b.ne    .Lpq_pop_fail
    mov     x0, x10
    add     x0, x0, #8
    adrp    x1, od_sbuf
    add     x1, x1, :lo12:od_sbuf
    mov     x2, #20
    bl      .Lcmp
    cbnz    w3, .Lpq_pop_fail
    b       .Lpq_pop_ok
.Lpq_pop_fail:
    add     x22, x22, #1
.Lpq_pop_ok:
    add     x27, x27, #1
    b       .Lpq_pop
.Lpq_next:
    add     x21, x21, #1
    b       .Lpq_loop
.Lpq_done:

    // --- обход истории как rev-list ---
    adrp    x19, hi_walk_tab
    add     x19, x19, :lo12:hi_walk_tab
    adrp    x20, hi_walk_count
    add     x20, x20, :lo12:hi_walk_count
    ldr     x20, [x20]
    mov     x21, #0
.Lwk_case:
    cmp     x21, x20
    b.hs    .Lwk_done
    mov     x9, #56
    mul     x23, x21, x9
    add     x23, x19, x23
    bl      .Lreset
    ldr     x24, [x23, #0]           // число коммитов
    ldr     x25, [x23, #8]           // записи коммитов
    ldr     x26, [x23, #16]          // сколько советов
    ldr     x27, [x23, #24]          // их индексы
    sub     sp, sp, #64
    str     x23, [sp, #0]            // запись таблицы обхода
    str     xzr, [sp, #8]            // выдано
    ldr     x9, [x23, #32]
    str     x9, [sp, #40]            // сколько ожидается
    ldr     x9, [x23, #48]
    str     x9, [sp, #48]            // 1 — как --no-merges
    mov     x9, #0
.Lwk_tips:
    cmp     x9, x26
    b.hs    .Lwk_pop
    add     x10, x27, x9, lsl #3
    ldr     x10, [x10]
    mov     x11, #56
    mul     x12, x10, x11
    add     x12, x12, x25            // запись коммита-совета
    mov     x0, x12
    ldr     x1, [x12, #24]
    str     x9, [sp, #32]            // счётчик советов переживёт вызов
    bl      .Lwk_push
    ldr     x9, [sp, #32]
    add     x9, x9, #1
    b       .Lwk_tips
.Lwk_pop:
    adrp    x9, od_queue
    add     x9, x9, :lo12:od_queue
    sub     sp, sp, #32
    str     x9, [sp, #0]
    adrp    x9, od_tbuf
    add     x9, x9, :lo12:od_tbuf
    str     x9, [sp, #8]
    adrp    x9, od_sbuf
    add     x9, x9, :lo12:od_sbuf
    str     x9, [sp, #16]
    mov     x0, sp
    bl      hist_pq_pop
    add     sp, sp, #32
    cbz     x0, .Lwk_pop_done
    adrp    x0, od_sbuf
    add     x0, x0, :lo12:od_sbuf
    mov     x1, x25
    mov     x2, x24
    bl      .Lwk_index
    cmp     x0, #0
    b.lt    .Lwk_pop_next            // чужой SHA — пропускаем
    str     x0, [sp, #16]            // индекс коммита
    mov     x9, #56
    mul     x9, x0, x9
    add     x9, x9, x25
    ldr     x10, [x9, #32]
    str     x10, [sp, #24]           // число родителей
    ldr     x11, [sp, #48]
    cbz     x11, .Lwk_record
    cmp     x10, #1
    b.hi    .Lwk_parents             // слияние скрыто (--no-merges)
.Lwk_record:
    ldr     x9, [sp, #0]
    ldr     x11, [x9, #40]           // ожидаемые индексы
    ldr     x10, [sp, #8]            // выдано
    ldr     x12, [sp, #40]           // сколько ожидается
    cmp     x10, x12
    b.hs    .Lwk_record_fail
    ldr     x14, [x11, x10, lsl #3]
    add     x28, x28, #1
    ldr     x15, [sp, #16]
    cmp     x14, x15
    b.ne    .Lwk_record_fail
    add     x10, x10, #1
    str     x10, [sp, #8]
    b       .Lwk_parents
.Lwk_record_fail:
    add     x22, x22, #1
    ldr     x10, [sp, #8]
    add     x10, x10, #1
    str     x10, [sp, #8]
.Lwk_parents:
    str     xzr, [sp, #32]           // номер родителя
.Lwk_parent_loop:
    ldr     x16, [sp, #32]
    ldr     x15, [sp, #24]
    cmp     x16, x15
    b.hs    .Lwk_pop_next
    ldr     x14, [sp, #16]
    mov     x9, #56
    mul     x9, x14, x9
    add     x9, x9, x25              // запись коммита
    add     x17, x9, #40
    ldr     x17, [x17, x16, lsl #3]  // индекс родителя
    mov     x11, #56
    mul     x12, x17, x11
    add     x12, x12, x25            // запись родителя
    mov     x0, x12
    ldr     x1, [x12, #24]
    bl      .Lwk_push
    ldr     x16, [sp, #32]
    add     x16, x16, #1
    str     x16, [sp, #32]
    b       .Lwk_parent_loop
.Lwk_pop_next:
    b       .Lwk_pop
.Lwk_pop_done:
    ldr     x10, [sp, #8]
    ldr     x12, [sp, #40]
    add     x28, x28, #1
    cmp     x10, x12
    b.eq    .Lwk_case_next
    add     x22, x22, #1
.Lwk_case_next:
    add     sp, sp, #64
    add     x21, x21, #1
    b       .Lwk_case
.Lwk_done:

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

// .Lreset: обнуляет таблицу «уже видели» и заголовок очереди.
// Меняет x0-x6.
.Lreset:
    stp     x29, x30, [sp, #-16]!
    adrp    x9, od_htbl
    add     x9, x9, :lo12:od_htbl
    mov     x10, #0
    movz    x11, #0x1800              // 6144 байта
.Lrs_loop:
    cmp     x10, x11
    b.hs    .Lrs_queue
    str     xzr, [x9, x10]
    add     x10, x10, #8
    b       .Lrs_loop
.Lrs_queue:
    adrp    x9, od_queue
    add     x9, x9, :lo12:od_queue
    mov     x10, #64
    str     x10, [x9]
    str     xzr, [x9, #8]
    ldp     x29, x30, [sp], #16
    ret

// .Lwk_push: x0 = 20 байт SHA, x1 = время — метка «видели» и очередь.
.Lwk_push:
    stp     x29, x30, [sp, #-32]!
    str     x0, [sp, #16]           // SHA
    str     x1, [sp, #24]           // время
    mov     x2, x0
    adrp    x0, od_htbl
    add     x0, x0, :lo12:od_htbl
    mov     x1, #8
    bl      .Lmkreq
    bl      hist_seen
    cbz     x0, .Lwp_new
    ldp     x29, x30, [sp], #32
    ret
.Lwp_new:
    ldr     x2, [sp, #16]
    ldr     x1, [sp, #24]
    adrp    x0, od_queue
    add     x0, x0, :lo12:od_queue
    bl      .Lmkreq
    bl      hist_pq_push
    ldp     x29, x30, [sp], #32
    ret

// .Lwk_index: x0 = 20 байт SHA, x1 = записи коммитов, x2 = сколько ->
// x0 = индекс коммита или -1.
.Lwk_index:
    mov     x9, #0
.Lwi_loop:
    cmp     x9, x2
    b.hs    .Lwi_none
    mov     x10, #56
    mul     x10, x9, x10
    add     x10, x10, x1
    ldr     x11, [x10, #0]
    ldr     x12, [x0, #0]
    cmp     x11, x12
    b.ne    .Lwi_next
    ldr     x11, [x10, #8]
    ldr     x12, [x0, #8]
    cmp     x11, x12
    b.ne    .Lwi_next
    ldr     w11, [x10, #16]
    ldr     w12, [x0, #16]
    cmp     w11, w12
    b.eq    .Lwi_found
.Lwi_next:
    add     x9, x9, #1
    b       .Lwi_loop
.Lwi_found:
    mov     x0, x9
    ret
.Lwi_none:
    mov     x0, #-1
    ret

// .Lcmp: x0 = фактические байты, x1 = ожидаемые, x2 = длина.
// w3 = 0 — совпало, 1 — нет.
// .Lmkreq: x0 = первое поле, x1 = второе, x2 = 20 байт SHA -> x0 = od_req,
// где SHA лежит по месту (так его ждут hist_seen и hist_pq_push).
.Lmkreq:
    adrp    x9, od_req
    add     x9, x9, :lo12:od_req
    str     x0, [x9, #0]
    str     x1, [x9, #8]
    mov     x10, #0
.Lmr_loop:
    cmp     x10, #20
    b.hs    .Lmr_done
    ldrb    w11, [x2, x10]
    add     x12, x9, #16
    strb    w11, [x12, x10]
    add     x10, x10, #1
    b       .Lmr_loop
.Lmr_done:
    mov     x0, x9
    ret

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
msg_pass:  .ascii "history: PASS, случаев: "
    .set msg_pass_len, . - msg_pass
msg_fail:  .ascii "history: FAIL, провалов: "
    .set msg_fail_len, . - msg_fail
msg_nl:    .ascii "\n"

    .section .bss
    .balign 8
od_htbl:
    .space 6144
od_queue:
    .space 1808
od_tbuf:
    .space 8
od_sbuf:
    .space 24
od_ibuf:
    .space 256
od_ires:
    .space 24
od_req:
    .space 48

    .section .note.GNU-stack,"",%progbits

    .include "build/vectors_history.inc"
