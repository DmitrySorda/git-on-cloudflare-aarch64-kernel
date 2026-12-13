// Харнесс модуля odb для AArch64: без libc, только write/exit.
// Векторы — build/vectors_odb.inc. Таблицы (по числу функций):
//   od_tne_tab  (72): тело, длина, курсор, флаг, смещение имени, длина имени,
//                     режим, смещение SHA, ожидаемый курсор;
//   od_tfe_tab  (56): тело, длина, имя, длина имени, флаг, режим, смещение SHA;
//   od_tgf_tab  (56): тело, длина, слово, длина слова, флаг, смещение
//                     значения, длина значения;
//   od_tt_tab   (48): тело, длина, флаг, тип, ожидаемый SHA, длина SHA;
//   od_oif_tab  (56): индекс, длина, 40 hex, флаг, тип, смещение, размер;
//   od_gif_tab  (48): .idx, длина, ключ, флаг, смещение, признак большой
//                     таблицы;
//   od_gipr_tab (64): .idx, длина, префикс, длина префикса, флаг, первый,
//                     за последним, совпадений;
//   od_su_tab   (40): индекс, длина, 40 hex, флаг, длина префикса;
//   od_fp_tab   (56): индекс, длина, префикс, длина префикса, флаг, SHA, длина;
//   od_pc_tab   (72): ключи, N, префикс, длина, буфер, M, ожиданий, байты, длина;
//   od_sp_tab   (40): ключи, N, 40 hex, флаг, длина префикса;
//   od_rd_tab  (120): запрос odb_resolve_deref целиком (11 полей) + флаг, тип,
//                     ожидаемый SHA, его длина.
// Потребитель векторов (этот файл и оба дифференциальных драйвера) обязан
// определить od_b20 (20 байт), od_out (256), od_tag (4096), od_tbl (2048) и
// callback od_cb (контекст = блок тел, смещение, буфер, длина), а перед фазой
// odb_resolve_deref — построить таблицу гнёзд по общему индексу
// (odb_idx_hash_build, n = 8).
//
// Код выхода = число провалов (0 — всё совпало).

    .include "tests/harness_util.inc"

    .text
    .global _start
_start:
    adrp    x26, od_tbl
    add     x26, x26, :lo12:od_tbl
    mov     x22, #0                  // провалы
    mov     x28, #0                  // сколько случаев прогнано

    // --- tree_next_entry ---
    adrp    x19, od_tne_tab
    add     x19, x19, :lo12:od_tne_tab
    adrp    x20, od_tne_count
    add     x20, x20, :lo12:od_tne_count
    ldr     x20, [x20]
    mov     x21, #0
.Ltne_loop:
    cmp     x21, x20
    b.hs    .Ltne_done
    mov     x9, #72
    mul     x23, x21, x9
    add     x23, x19, x23
    ldr     x24, [x23, #0]           // тело
    ldr     x1, [x23, #8]
    ldr     x9, [x23, #16]
    mov     x2, x9                   // курсор (0 — первый вызов)
    cbz     x2, .Ltne_call
    add     x2, x24, x2
.Ltne_call:
    mov     x0, x24
    bl      tree_next_entry
    mov     x25, x4                  // курсор следующего вызова
    add     x28, x28, #1
    ldr     x9, [x23, #24]           // ожидаемый флаг
    cmp     x9, #1
    b.eq    .Ltne_full
    // записей нет (0) или тело не по формату (-1): x0 равен ожиданию
    cmp     x0, x9
    b.ne    .Ltne_fail
    b       .Ltne_chk_cursor
.Ltne_full:
    // x0 = указатель на имя, x1 = длина имени, x2 = режим, x3 = SHA
    ldr     x9, [x23, #32]
    add     x9, x9, x24
    cmp     x0, x9
    b.ne    .Ltne_fail
    ldr     x9, [x23, #40]
    cmp     x1, x9
    b.ne    .Ltne_fail
    ldr     x9, [x23, #48]
    cmp     x2, x9
    b.ne    .Ltne_fail
    ldr     x9, [x23, #56]
    add     x9, x9, x24
    cmp     x3, x9
    b.ne    .Ltne_fail
.Ltne_chk_cursor:
    ldr     x9, [x23, #64]
    add     x9, x9, x24
    cmp     x25, x9
    b.ne    .Ltne_fail
    b       .Ltne_next
.Ltne_fail:
    add     x22, x22, #1
.Ltne_next:
    add     x21, x21, #1
    b       .Ltne_loop
.Ltne_done:

    // --- tree_find_entry ---
    adrp    x19, od_tfe_tab
    add     x19, x19, :lo12:od_tfe_tab
    adrp    x20, od_tfe_count
    add     x20, x20, :lo12:od_tfe_count
    ldr     x20, [x20]
    mov     x21, #0
.Ltfe_loop:
    cmp     x21, x20
    b.hs    .Ltfe_done
    mov     x9, #56
    mul     x23, x21, x9
    add     x23, x19, x23
    ldr     x24, [x23, #0]
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    ldr     x2, [x23, #16]
    ldr     x3, [x23, #24]
    bl      tree_find_entry
    add     x28, x28, #1
    ldr     x9, [x23, #32]
    cmp     x0, x9
    b.ne    .Ltfe_fail
    cmp     x0, #1
    b.ne    .Ltfe_next
    ldr     x9, [x23, #40]
    cmp     x1, x9
    b.ne    .Ltfe_fail
    ldr     x9, [x23, #48]
    add     x9, x9, x24
    cmp     x2, x9
    b.ne    .Ltfe_fail
    b       .Ltfe_next
.Ltfe_fail:
    add     x22, x22, #1
.Ltfe_next:
    add     x21, x21, #1
    b       .Ltfe_loop
.Ltfe_done:

    // --- tag_field ---
    adrp    x19, od_tgf_tab
    add     x19, x19, :lo12:od_tgf_tab
    adrp    x20, od_tgf_count
    add     x20, x20, :lo12:od_tgf_count
    ldr     x20, [x20]
    mov     x21, #0
.Ltgf_loop:
    cmp     x21, x20
    b.hs    .Ltgf_done
    mov     x9, #56
    mul     x23, x21, x9
    add     x23, x19, x23
    ldr     x24, [x23, #0]
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    ldr     x2, [x23, #16]
    ldr     x3, [x23, #24]
    bl      tag_field
    add     x28, x28, #1
    ldr     x9, [x23, #32]
    cbz     x9, .Ltgf_none
    cbz     x0, .Ltgf_fail
    ldr     x9, [x23, #40]
    add     x9, x9, x24
    cmp     x0, x9
    b.ne    .Ltgf_fail
    ldr     x9, [x23, #48]
    cmp     x1, x9
    b.ne    .Ltgf_fail
    b       .Ltgf_next
.Ltgf_none:
    cbnz    x0, .Ltgf_fail
    b       .Ltgf_next
.Ltgf_fail:
    add     x22, x22, #1
.Ltgf_next:
    add     x21, x21, #1
    b       .Ltgf_loop
.Ltgf_done:

    // --- tag_target ---
    adrp    x19, od_tt_tab
    add     x19, x19, :lo12:od_tt_tab
    adrp    x20, od_tt_count
    add     x20, x20, :lo12:od_tt_count
    ldr     x20, [x20]
    mov     x21, #0
.Ltt_loop:
    cmp     x21, x20
    b.hs    .Ltt_done
    mov     x9, #48
    mul     x23, x21, x9
    add     x23, x19, x23
    adrp    x9, od_b20
    add     x9, x9, :lo12:od_b20
    str     x23, [sp, #-32]!        // запрос {тело, длина, буфер}
    ldr     x10, [x23, #0]
    str     x10, [sp, #0]
    ldr     x10, [x23, #8]
    str     x10, [sp, #8]
    str     x9, [sp, #16]
    mov     x0, sp
    bl      tag_target
    add     sp, sp, #32
    add     x28, x28, #1
    ldr     x9, [x23, #16]
    cmp     x0, x9
    b.ne    .Ltt_fail
    cbz     x0, .Ltt_next
    ldr     x9, [x23, #24]
    cmp     x1, x9
    b.ne    .Ltt_fail
    adrp    x10, od_b20
    add     x10, x10, :lo12:od_b20
    ldr     x9, [x23, #32]
    ldr     x11, [x23, #40]
    mov     x0, x10
    mov     x1, x9
    mov     x2, x11
    bl      .Lcmp
    cbnz    w3, .Ltt_fail
    b       .Ltt_next
.Ltt_fail:
    add     x22, x22, #1
.Ltt_next:
    add     x21, x21, #1
    b       .Ltt_loop
.Ltt_done:

    // --- odb_idx_find ---
    adrp    x19, od_oif_tab
    add     x19, x19, :lo12:od_oif_tab
    adrp    x20, od_oif_count
    add     x20, x20, :lo12:od_oif_count
    ldr     x20, [x20]
    mov     x21, #0
.Loif_loop:
    cmp     x21, x20
    b.hs    .Loif_done
    mov     x9, #56
    mul     x23, x21, x9
    add     x23, x19, x23
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    ldr     x2, [x23, #16]
    bl      odb_idx_find
    add     x28, x28, #1
    ldr     x9, [x23, #24]
    cmp     x0, x9
    b.ne    .Loif_fail
    cmp     x0, #1
    b.ne    .Loif_next
    ldr     x9, [x23, #32]
    cmp     x1, x9
    b.ne    .Loif_fail
    ldr     x9, [x23, #40]
    cmp     x2, x9
    b.ne    .Loif_fail
    ldr     x9, [x23, #48]
    cmp     x3, x9
    b.ne    .Loif_fail
    b       .Loif_next
.Loif_fail:
    add     x22, x22, #1
.Loif_next:
    add     x21, x21, #1
    b       .Loif_loop
.Loif_done:

    // --- odb_gitidx_find ---
    adrp    x19, od_gif_tab
    add     x19, x19, :lo12:od_gif_tab
    adrp    x20, od_gif_count
    add     x20, x20, :lo12:od_gif_count
    ldr     x20, [x20]
    mov     x21, #0
.Lgif_loop:
    cmp     x21, x20
    b.hs    .Lgif_done
    mov     x9, #48
    mul     x23, x21, x9
    add     x23, x19, x23
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    ldr     x2, [x23, #16]
    bl      odb_gitidx_find
    add     x28, x28, #1
    ldr     x9, [x23, #24]
    cmp     x0, x9
    b.ne    .Lgif_fail
    cmp     x0, #1
    b.ne    .Lgif_next
    ldr     x9, [x23, #32]
    cmp     x1, x9
    b.ne    .Lgif_fail
    ldr     x9, [x23, #40]
    cmp     x2, x9
    b.ne    .Lgif_fail
    b       .Lgif_next
.Lgif_fail:
    add     x22, x22, #1
.Lgif_next:
    add     x21, x21, #1
    b       .Lgif_loop
.Lgif_done:

    // --- odb_gitidx_prefix_range ---
    adrp    x19, od_gipr_tab
    add     x19, x19, :lo12:od_gipr_tab
    adrp    x20, od_gipr_count
    add     x20, x20, :lo12:od_gipr_count
    ldr     x20, [x20]
    mov     x21, #0
.Lgipr_loop:
    cmp     x21, x20
    b.hs    .Lgipr_done
    mov     x9, #64
    mul     x23, x21, x9
    add     x23, x19, x23
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    ldr     x2, [x23, #16]
    ldr     x3, [x23, #24]
    bl      odb_gitidx_prefix_range
    add     x28, x28, #1
    ldr     x9, [x23, #32]
    cmp     x0, x9
    b.ne    .Lgipr_fail
    ldr     x9, [x23, #40]
    cmp     x1, x9
    b.ne    .Lgipr_fail
    ldr     x9, [x23, #48]
    cmp     x2, x9
    b.ne    .Lgipr_fail
    ldr     x9, [x23, #56]
    cmp     x3, x9
    b.ne    .Lgipr_fail
    b       .Lgipr_next
.Lgipr_fail:
    add     x22, x22, #1
.Lgipr_next:
    add     x21, x21, #1
    b       .Lgipr_loop
.Lgipr_done:

    // --- odb_shortest_unique ---
    adrp    x19, od_su_tab
    add     x19, x19, :lo12:od_su_tab
    adrp    x20, od_su_count
    add     x20, x20, :lo12:od_su_count
    ldr     x20, [x20]
    mov     x21, #0
.Lsu_loop:
    cmp     x21, x20
    b.hs    .Lsu_done
    mov     x9, #40
    mul     x23, x21, x9
    add     x23, x19, x23
    adrp    x10, od_res
    add     x10, x10, :lo12:od_res
    mov     x11, #0
    str     x11, [x10]
    str     x23, [sp, #-32]!
    ldr     x9, [x23, #0]
    str     x9, [sp, #0]
    ldr     x9, [x23, #8]
    str     x9, [sp, #8]
    ldr     x9, [x23, #16]
    str     x9, [sp, #16]
    str     x10, [sp, #24]
    mov     x0, sp
    bl      odb_shortest_unique
    add     sp, sp, #32
    add     x28, x28, #1
    ldr     x9, [x23, #24]
    cmp     x0, x9
    b.ne    .Lsu_fail
    adrp    x10, od_res
    add     x10, x10, :lo12:od_res
    ldr     x9, [x23, #32]
    ldr     x10, [x10]
    cmp     x10, x9
    b.ne    .Lsu_fail
    b       .Lsu_next
.Lsu_fail:
    add     x22, x22, #1
.Lsu_next:
    add     x21, x21, #1
    b       .Lsu_loop
.Lsu_done:

    // --- odb_find_prefix ---
    adrp    x19, od_fp_tab
    add     x19, x19, :lo12:od_fp_tab
    adrp    x20, od_fp_count
    add     x20, x20, :lo12:od_fp_count
    ldr     x20, [x20]
    mov     x21, #0
.Lfp_loop:
    cmp     x21, x20
    b.hs    .Lfp_done
    mov     x9, #56
    mul     x23, x21, x9
    add     x23, x19, x23
    str     x23, [sp, #-48]!
    ldr     x9, [x23, #0]
    str     x9, [sp, #0]
    ldr     x9, [x23, #8]
    str     x9, [sp, #8]
    ldr     x9, [x23, #16]
    str     x9, [sp, #16]
    ldr     x9, [x23, #24]
    str     x9, [sp, #24]
    adrp    x9, od_b20
    add     x9, x9, :lo12:od_b20
    str     x9, [sp, #32]
    mov     x0, sp
    bl      odb_find_prefix
    add     sp, sp, #48
    add     x28, x28, #1
    ldr     x9, [x23, #32]
    cmp     x0, x9
    b.ne    .Lfp_fail
    cmp     x0, #1
    b.ne    .Lfp_next
    adrp    x10, od_b20
    add     x10, x10, :lo12:od_b20
    ldr     x9, [x23, #40]
    ldr     x11, [x23, #48]
    mov     x0, x10
    mov     x1, x9
    mov     x2, x11
    bl      .Lcmp
    cbnz    w3, .Lfp_fail
    b       .Lfp_next
.Lfp_fail:
    add     x22, x22, #1
.Lfp_next:
    add     x21, x21, #1
    b       .Lfp_loop
.Lfp_done:

    // --- odb_prefix_candidates ---
    adrp    x19, od_pc_tab
    add     x19, x19, :lo12:od_pc_tab
    adrp    x20, od_pc_count
    add     x20, x20, :lo12:od_pc_count
    ldr     x20, [x20]
    mov     x21, #0
.Lpc_loop:
    cmp     x21, x20
    b.hs    .Lpc_done
    mov     x9, #72
    mul     x23, x21, x9
    add     x23, x19, x23
    str     x23, [sp, #-64]!
    ldr     x9, [x23, #0]
    str     x9, [sp, #0]
    ldr     x9, [x23, #8]
    str     x9, [sp, #8]
    ldr     x9, [x23, #16]
    str     x9, [sp, #16]
    ldr     x9, [x23, #24]
    str     x9, [sp, #24]
    adrp    x9, od_out
    add     x9, x9, :lo12:od_out
    str     x9, [sp, #32]
    ldr     x9, [x23, #40]
    str     x9, [sp, #40]
    mov     x0, sp
    bl      odb_prefix_candidates
    add     sp, sp, #64
    add     x28, x28, #1
    ldr     x9, [x23, #48]
    cmp     x0, x9
    b.ne    .Lpc_fail
    // сверяем записанные байты (первые min(ответ, M) ключей)
    ldr     x9, [x23, #56]           // ожидаемые байты
    ldr     x10, [x23, #64]          // их длина
    adrp    x11, od_out
    add     x11, x11, :lo12:od_out
    mov     x0, x11
    mov     x1, x9
    mov     x2, x10
    bl      .Lcmp
    cbnz    w3, .Lpc_fail
    b       .Lpc_next
.Lpc_fail:
    add     x22, x22, #1
.Lpc_next:
    add     x21, x21, #1
    b       .Lpc_loop
.Lpc_done:

    // --- odb_shortest_prefix ---
    adrp    x19, od_sp_tab
    add     x19, x19, :lo12:od_sp_tab
    adrp    x20, od_sp_count
    add     x20, x20, :lo12:od_sp_count
    ldr     x20, [x20]
    mov     x21, #0
.Lsp_loop:
    cmp     x21, x20
    b.hs    .Lsp_done
    mov     x9, #40
    mul     x23, x21, x9
    add     x23, x19, x23
    adrp    x10, od_res
    add     x10, x10, :lo12:od_res
    mov     x11, #0
    str     x11, [x10]
    str     x23, [sp, #-32]!
    ldr     x9, [x23, #0]
    str     x9, [sp, #0]
    ldr     x9, [x23, #8]
    str     x9, [sp, #8]
    ldr     x9, [x23, #16]
    str     x9, [sp, #16]
    str     x10, [sp, #24]
    mov     x0, sp
    bl      odb_shortest_prefix
    add     sp, sp, #32
    add     x28, x28, #1
    ldr     x9, [x23, #24]
    cmp     x0, x9
    b.ne    .Lsp_fail
    adrp    x10, od_res
    add     x10, x10, :lo12:od_res
    ldr     x9, [x23, #32]
    ldr     x10, [x10]
    cmp     x10, x9
    b.ne    .Lsp_fail
    b       .Lsp_next
.Lsp_fail:
    add     x22, x22, #1
.Lsp_next:
    add     x21, x21, #1
    b       .Lsp_loop
.Lsp_done:

    // --- odb_resolve_deref: сначала таблица гнёзд по общему индексу ---
    adrp    x19, od_rd_tab
    add     x19, x19, :lo12:od_rd_tab
    adrp    x20, od_rd_count
    add     x20, x20, :lo12:od_rd_count
    ldr     x20, [x20]
    // таблицу строим по запросу первой строки: индекс и длина из od_rd_tab
    ldr     x9, [x19, #0]
    str     x9, [sp, #-32]!
    ldr     x9, [x19, #8]
    str     x9, [sp, #8]
    adrp    x10, od_tbl
    add     x10, x10, :lo12:od_tbl
    str     x10, [sp, #16]           // таблица
    mov     x10, #8
    str     x10, [sp, #24]           // n = 8
    mov     x0, sp
    bl      odb_idx_hash_build
    add     sp, sp, #32
    mov     x21, #0
.Lrd_loop:
    cmp     x21, x20
    b.hs    .Lrd_done
    mov     x9, #120
    mul     x23, x21, x9
    add     x23, x19, x23
    adrp    x10, od_b20
    add     x10, x10, :lo12:od_b20
    mov     x0, x23
    bl      odb_resolve_deref
    add     x28, x28, #1
    ldr     x9, [x23, #88]
    cmp     x0, x9
    b.ne    .Lrd_fail
    cmp     x0, #1
    b.ne    .Lrd_next
    ldr     x9, [x23, #96]
    cmp     x1, x9
    b.ne    .Lrd_fail
    adrp    x10, od_b20
    add     x10, x10, :lo12:od_b20
    ldr     x9, [x23, #104]
    ldr     x11, [x23, #112]
    mov     x0, x10
    mov     x1, x9
    mov     x2, x11
    bl      .Lcmp
    cbnz    w3, .Lrd_fail
    b       .Lrd_next
.Lrd_fail:
    add     x22, x22, #1
.Lrd_next:
    add     x21, x21, #1
    b       .Lrd_loop
.Lrd_done:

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

// od_cb: callback чтения тела для odb_resolve_deref. x0 = контекст (блок
// тел), x1 = смещение, x2 = буфер, x3 = длина -> x0 = сколько скопировано.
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
msg_pass:  .ascii "odb: PASS, случаев: "
    .set msg_pass_len, . - msg_pass
msg_fail:  .ascii "odb: FAIL, провалов: "
    .set msg_fail_len, . - msg_fail
msg_nl:    .ascii "\n"

    .section .bss
    .balign 8
od_b20:
    .space 20
od_out:
    .space 256
od_tag:
    .space 4096
od_tbl:
    .space 2048
od_res:
    .space 8

    .section .note.GNU-stack,"",%progbits

    .include "build/vectors_odb.inc"