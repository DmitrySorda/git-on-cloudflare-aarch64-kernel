// Харнесс дельты git для AArch64: без libc, только write/exit.
// Векторы — build/vectors_delta.inc. Фазы идут в порядке x86-64 ядра:
//
//   1. delta_varint        — 20 случаев (1..5 байт, стыки 127/128/16383/16384);
//   2. delta_insert_instr  — 9 случаев (счётчик 1..127);
//   3. delta_copy_instr    — 19 случаев (биты присутствия, границы 64/255/
//                            65535/65536/максимум);
//   4. delta_emit_copies   — 10 случаев (длины длиннее 65536 режутся);
//   5. delta_flush_literals— 10 случаев (блоки по 127 байт);
//   6. delta_match_len     — 10 случаев (в том числе предел 0 и 1);
//   7. delta_hash4         — 11 случаев (включая пару столкновения);
//   8. delta_create        — 28 случаев (25 на данных из .inc, 3 на базе
//                            предела 262144/262145, данные генерируются);
//   9. delta_apply         — 21 случай (успех, обрезанная дельта, мусорный
//                            заголовок, пустая дельта, копия за базой,
//                            нехватка места -2, размер не сошёлся);
//  10. delta_varint_at     — 14 случаев (обрыв, переполнение, курсор);
//  11. кэш последней базы — 3 случая (повторный вызов delta_create с той же
//                            парой база/длина: та же дельта, счётчик
//                            delta_index_reuses вырос).
//
// Код выхода = число провалов (0 — всё совпало). Таблица, счётчики и буферы
// живут в callee-saved (x19-x28): попутно проверяется, что функции их не портят.

    .include "tests/harness_util.inc"

    .text
    .global _start
_start:
    mov     x22, #0                  // провалы
    mov     x23, #0                  // сколько случаев прогнано

// --- 1. delta_varint -----------------------------------------------------
    adrp    x19, varint_tab
    add     x19, x19, :lo12:varint_tab
    adrp    x20, varint_count
    add     x20, x20, :lo12:varint_count
    ldr     x20, [x20]
    adrp    x25, out_buf
    add     x25, x25, :lo12:out_buf
    mov     x21, #0
.Lp1_next:
    cmp     x21, x20
    b.hs    .Lp1_done
    mov     x24, #24
    mul     x24, x21, x24
    add     x24, x19, x24
    ldr     w0, [x24, #0]
    mov     x1, x25
    bl      delta_varint
    add     x23, x23, #1
    ldr     x1, [x24, #8]
    ldr     x2, [x24, #16]
    mov     x3, x25
    bl      .Lcmp_res
    cbz     w0, .Lp1_fail
    b       .Lp1_adv
.Lp1_fail:
    add     x22, x22, #1
.Lp1_adv:
    add     x21, x21, #1
    b       .Lp1_next
.Lp1_done:

// --- 2. delta_insert_instr -----------------------------------------------
    adrp    x19, insert_tab
    add     x19, x19, :lo12:insert_tab
    adrp    x20, insert_count
    add     x20, x20, :lo12:insert_count
    ldr     x20, [x20]
    adrp    x25, out_buf
    add     x25, x25, :lo12:out_buf
    mov     x21, #0
.Lp2_next:
    cmp     x21, x20
    b.hs    .Lp2_done
    lsl     x24, x21, #5
    add     x24, x19, x24
    ldr     x1, [x24, #0]
    ldr     w0, [x24, #8]
    mov     x2, x25
    bl      delta_insert_instr
    add     x23, x23, #1
    ldr     x1, [x24, #16]
    ldr     x2, [x24, #24]
    mov     x3, x25
    bl      .Lcmp_res
    cbz     w0, .Lp2_fail
    b       .Lp2_adv
.Lp2_fail:
    add     x22, x22, #1
.Lp2_adv:
    add     x21, x21, #1
    b       .Lp2_next
.Lp2_done:

// --- 3. delta_copy_instr -------------------------------------------------
    adrp    x19, copy_tab
    add     x19, x19, :lo12:copy_tab
    adrp    x20, copy_count
    add     x20, x20, :lo12:copy_count
    ldr     x20, [x20]
    adrp    x25, out_buf
    add     x25, x25, :lo12:out_buf
    mov     x21, #0
.Lp3_next:
    cmp     x21, x20
    b.hs    .Lp3_done
    lsl     x24, x21, #5
    add     x24, x19, x24
    ldr     w0, [x24, #0]
    ldr     w1, [x24, #8]
    mov     x2, x25
    bl      delta_copy_instr
    add     x23, x23, #1
    ldr     x1, [x24, #16]
    ldr     x2, [x24, #24]
    mov     x3, x25
    bl      .Lcmp_res
    cbz     w0, .Lp3_fail
    b       .Lp3_adv
.Lp3_fail:
    add     x22, x22, #1
.Lp3_adv:
    add     x21, x21, #1
    b       .Lp3_next
.Lp3_done:

// --- 4. delta_emit_copies ------------------------------------------------
    adrp    x19, emit_tab
    add     x19, x19, :lo12:emit_tab
    adrp    x20, emit_count
    add     x20, x20, :lo12:emit_count
    ldr     x20, [x20]
    adrp    x25, out_buf
    add     x25, x25, :lo12:out_buf
    mov     x21, #0
.Lp4_next:
    cmp     x21, x20
    b.hs    .Lp4_done
    lsl     x24, x21, #5
    add     x24, x19, x24
    ldr     w0, [x24, #0]
    ldr     w1, [x24, #8]
    mov     x2, x25
    bl      delta_emit_copies
    add     x23, x23, #1
    ldr     x1, [x24, #16]
    ldr     x2, [x24, #24]
    mov     x3, x25
    bl      .Lcmp_res
    cbz     w0, .Lp4_fail
    b       .Lp4_adv
.Lp4_fail:
    add     x22, x22, #1
.Lp4_adv:
    add     x21, x21, #1
    b       .Lp4_next
.Lp4_done:

// --- 5. delta_flush_literals ---------------------------------------------
    adrp    x19, flush_tab
    add     x19, x19, :lo12:flush_tab
    adrp    x20, flush_count
    add     x20, x20, :lo12:flush_count
    ldr     x20, [x20]
    adrp    x25, out_buf
    add     x25, x25, :lo12:out_buf
    mov     x21, #0
.Lp5_next:
    cmp     x21, x20
    b.hs    .Lp5_done
    lsl     x24, x21, #5
    add     x24, x19, x24
    ldr     x0, [x24, #0]
    ldr     w1, [x24, #8]
    mov     x2, x25
    bl      delta_flush_literals
    add     x23, x23, #1
    ldr     x1, [x24, #16]
    ldr     x2, [x24, #24]
    mov     x3, x25
    bl      .Lcmp_res
    cbz     w0, .Lp5_fail
    b       .Lp5_adv
.Lp5_fail:
    add     x22, x22, #1
.Lp5_adv:
    add     x21, x21, #1
    b       .Lp5_next
.Lp5_done:

// --- 6. delta_match_len --------------------------------------------------
    adrp    x19, match_tab
    add     x19, x19, :lo12:match_tab
    adrp    x20, match_count
    add     x20, x20, :lo12:match_count
    ldr     x20, [x20]
    mov     x21, #0
.Lp6_next:
    cmp     x21, x20
    b.hs    .Lp6_done
    lsl     x24, x21, #5
    add     x24, x19, x24
    ldr     x0, [x24, #0]
    ldr     x1, [x24, #8]
    ldr     w2, [x24, #16]
    bl      delta_match_len
    add     x23, x23, #1
    ldr     x1, [x24, #24]
    cmp     x0, x1
    b.eq    .Lp6_adv
    add     x22, x22, #1
.Lp6_adv:
    add     x21, x21, #1
    b       .Lp6_next
.Lp6_done:

// --- 7. delta_hash4 ------------------------------------------------------
    adrp    x19, hash_tab
    add     x19, x19, :lo12:hash_tab
    adrp    x20, hash_count
    add     x20, x20, :lo12:hash_count
    ldr     x20, [x20]
    mov     x21, #0
.Lp7_next:
    cmp     x21, x20
    b.hs    .Lp7_done
    lsl     x24, x21, #4
    add     x24, x19, x24
    ldr     w0, [x24, #0]
    bl      delta_hash4
    add     x23, x23, #1
    ldr     w1, [x24, #8]
    cmp     w0, w1
    b.eq    .Lp7_adv
    add     x22, x22, #1
.Lp7_adv:
    add     x21, x21, #1
    b       .Lp7_next
.Lp7_done:

// --- 8. delta_create -----------------------------------------------------
    adrp    x19, create_tab
    add     x19, x19, :lo12:create_tab
    adrp    x20, create_count
    add     x20, x20, :lo12:create_count
    ldr     x20, [x20]
    adrp    x27, big_base
    add     x27, x27, :lo12:big_base
    adrp    x28, big_tgt
    add     x28, x28, :lo12:big_tgt
    adrp    x25, out_buf
    add     x25, x25, :lo12:out_buf
    mov     x21, #0
.Lp8_next:
    cmp     x21, x20
    b.hs    .Lp8_done
    mov     x24, #56
    mul     x24, x21, x24
    add     x24, x19, x24
    ldr     x26, [x24, #48]          // fill_id
    cbz     x26, .Lp8_stored
    // данные по рецепту: base[i] = target[i] = (i*37+11) & 0xFF
    ldr     x0, [x24, #8]
    mov     x1, x27
    bl      .Lfill
    ldr     x0, [x24, #24]
    mov     x1, x28
    bl      .Lfill
    mov     x0, x27
    ldr     x1, [x24, #8]
    mov     x2, x28
    ldr     x3, [x24, #24]
    b       .Lp8_call
.Lp8_stored:
    ldr     x0, [x24, #0]
    ldr     x1, [x24, #8]
    ldr     x2, [x24, #16]
    ldr     x3, [x24, #24]
.Lp8_call:
    mov     x4, x25
    bl      delta_create
    add     x23, x23, #1
    ldr     x1, [x24, #32]
    ldr     x2, [x24, #40]
    mov     x3, x25
    bl      .Lcmp_res
    cbz     w0, .Lp8_fail
    b       .Lp8_adv
.Lp8_fail:
    add     x22, x22, #1
.Lp8_adv:
    add     x21, x21, #1
    b       .Lp8_next
.Lp8_done:

// --- 9. delta_apply ------------------------------------------------------
    adrp    x19, apply_tab
    add     x19, x19, :lo12:apply_tab
    adrp    x20, apply_count
    add     x20, x20, :lo12:apply_count
    ldr     x20, [x20]
    adrp    x25, apply_buf
    add     x25, x25, :lo12:apply_buf
    mov     x21, #0
.Lp9_next:
    cmp     x21, x20
    b.hs    .Lp9_done
    lsl     x24, x21, #6
    add     x24, x19, x24
    ldr     x0, [x24, #0]
    ldr     x1, [x24, #8]
    ldr     x2, [x24, #16]
    ldr     x3, [x24, #24]
    mov     x4, x25
    ldr     x5, [x24, #32]
    bl      delta_apply
    add     x23, x23, #1
    ldr     x1, [x24, #40]           // ожидаемый код
    cmp     x0, x1
    b.ne    .Lp9_fail
    cmp     x1, #0
    b.lt    .Lp9_adv                  // отказ: байты не сравниваем
    ldr     x1, [x24, #48]           // ожидаемая длина
    ldr     x2, [x24, #56]           // ожидаемые байты
    mov     x3, x25
    bl      .Lcmp_res
    cbz     w0, .Lp9_fail
    b       .Lp9_adv
.Lp9_fail:
    add     x22, x22, #1
.Lp9_adv:
    add     x21, x21, #1
    b       .Lp9_next
.Lp9_done:

// --- 10. delta_varint_at -------------------------------------------------
    adrp    x19, at_tab
    add     x19, x19, :lo12:at_tab
    adrp    x20, at_count
    add     x20, x20, :lo12:at_count
    ldr     x20, [x20]
    mov     x21, #0
.Lp10_next:
    cmp     x21, x20
    b.hs    .Lp10_done
    mov     x24, #48
    mul     x24, x21, x24
    add     x24, x19, x24
    ldr     x0, [x24, #0]
    ldr     x1, [x24, #8]
    ldr     x2, [x24, #16]
    bl      delta_varint_at
    add     x23, x23, #1
    ldr     x3, [x24, #24]           // ожидаемый флаг
    cmp     x0, x3
    b.ne    .Lp10_fail
    ldr     x3, [x24, #32]           // ожидаемое значение
    cmp     x1, x3
    b.ne    .Lp10_fail
    ldr     x3, [x24, #40]           // ожидаемый курсор
    cmp     x2, x3
    b.ne    .Lp10_fail
    b       .Lp10_adv
.Lp10_fail:
    add     x22, x22, #1
.Lp10_adv:
    add     x21, x21, #1
    b       .Lp10_next
.Lp10_done:

// --- 11. кэш последней базы ---------------------------------------------
// Первый вызов уже был в фазе 8, но с другими указателями. Здесь два вызова
// подряд с одной и той же парой: дельта та же, счётчик переиспользований вырос.
    adrp    x19, create_tab
    add     x19, x19, :lo12:create_tab
    adrp    x25, out_buf
    add     x25, x25, :lo12:out_buf
    adrp    x26, apply_buf
    add     x26, x26, :lo12:apply_buf
    adrp    x24, delta_index_reuses
    add     x24, x24, :lo12:delta_index_reuses
    ldr     x27, [x24]               // счётчик до
    ldr     x0, [x19, #0]
    ldr     x1, [x19, #8]
    ldr     x2, [x19, #16]
    ldr     x3, [x19, #24]
    mov     x4, x25
    bl      delta_create
    add     x23, x23, #1
    ldr     x1, [x19, #32]
    ldr     x2, [x19, #40]
    mov     x3, x25
    bl      .Lcmp_res
    cbz     w0, .Lp11_f1
    b       .Lp11_f1_done
.Lp11_f1:
    add     x22, x22, #1
.Lp11_f1_done:
    // второй вызов — та же пара (указатель, длина)
    ldr     x0, [x19, #0]
    ldr     x1, [x19, #8]
    ldr     x2, [x19, #16]
    ldr     x3, [x19, #24]
    mov     x4, x26
    bl      delta_create
    add     x23, x23, #1
    ldr     x1, [x19, #32]
    ldr     x2, [x19, #40]
    mov     x3, x26
    bl      .Lcmp_res
    cbz     w0, .Lp11_f2
    b       .Lp11_f2_done
.Lp11_f2:
    add     x22, x22, #1
.Lp11_f2_done:
    // счётчик переиспользований должен вырасти ровно на единицу
    add     x23, x23, #1
    ldr     x28, [x24]
    sub     x28, x28, x27
    cmp     x28, #1
    b.eq    .Lreport
    add     x22, x22, #1

// --- итог ---------------------------------------------------------------
.Lreport:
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
    mov     x0, x23
    bl      hw_print_u64
    adrp    x1, msg_nl
    add     x1, x1, :lo12:msg_nl
    mov     x2, #1
    bl      hw_print_str
    mov     x0, #0
    bl      hw_exit

// .Lcmp_res: x0 = фактическая длина, x1 = ожидаемая, x2 = ожидаемые байты,
// x3 = фактические байты. w0 = 1 — совпало, 0 — нет. Меняет x4-x7.
.Lcmp_res:
    cmp     x0, x1
    b.ne    .Lcmp_no
    mov     x4, #0
.Lcmp_loop:
    cmp     x4, x1
    b.hs    .Lcmp_yes
    ldrb    w6, [x2, x4]
    ldrb    w7, [x3, x4]
    cmp     w6, w7
    b.ne    .Lcmp_no
    add     x4, x4, #1
    b       .Lcmp_loop
.Lcmp_yes:
    mov     w0, #1
    ret
.Lcmp_no:
    mov     w0, #0
    ret

// .Lfill: x0 = длина, x1 = буфер -> буфер[i] = (i*37+11) & 0xFF.
// Тот же генератор, что в python-модели (data_pattern). Меняет x4, w5, w6.
.Lfill:
    mov     x4, #0
.Lfill_loop:
    cmp     x4, x0
    b.hs    .Lfill_done
    mov     w5, w4
    mov     w6, #37
    mul     w5, w5, w6
    add     w5, w5, #11
    strb    w5, [x1, x4]
    add     x4, x4, #1
    b       .Lfill_loop
.Lfill_done:
    ret

    .section .rodata
msg_pass:  .ascii "delta: PASS, случаев: "
    .set msg_pass_len, . - msg_pass
msg_fail:  .ascii "delta: FAIL, провалов: "
    .set msg_fail_len, . - msg_fail
msg_nl:    .ascii "\n"

    .section .bss
    .balign 8
out_buf:   .space 131072             // кодовые буферы примитивов
apply_buf: .space 70000              // вывод delta_apply (копия 65536)
big_base:  .space 262145             // база для случаев предела
big_tgt:   .space 4096

    .section .note.GNU-stack,"",%progbits

    .include "build/vectors_delta.inc"
