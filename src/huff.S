// Динамический Хаффман: кодовые длины по частотам и канонические коды.
// Порт x86-64 ядра (src/huff.asm основного проекта), символы 1:1 — args по
// x0/x1/x2/x3 вместо RDI/RSI/RDX/RCX:
//
//   huff_lengths:  x0 = частоты (u32), w1 = число символов, w2 = предел бит,
//                  x3 = длины (байты). x0 = максимальная длина.
//                  Если дерево глубже предела, частоты сжимаются вдвое и
//                  дерево строится заново — длины всегда не больше предела.
//   huff_pick_min: нет аргументов (состояние в .bss). w0 = номер следующего
//                  узла в порядке возрастания частоты.
//   huff_codes:    x0 = длины (байты), w1 = число символов, x2 = коды (u32),
//                  x3 = рабочий массив под счётчики длин (40 dwords).
//
// Алгоритм перенесён один в один, потому что от него зависят БАЙТЫ сжатого
// потока: частоты копируются в .bss, символы с ненулевой частотой собираются
// в order[] и сортируются устойчивой вставкой по возрастанию частоты; затем
// два самых лёгких узла сливаются (очередь листьев mia и очередь узлов mib,
// при равенстве частот берётся лист); глубина символа — длина цепочки parent.
// Символов меньше двух не бывает: нулевые частоты поднимаются до 1, пока
// ненулевых не станет два (так же, как в x86-64 ядре, — это нужно, чтобы
// дерево вообще построилось, даже для пустого кода).
//
// Состояние в .bss (как в x86-64): huff_nfreq[1024], huff_parent[1024],
// huff_order[320], huff_next_code[40] и счётчики n_syms/node_base/nmade/mia/
// mib/need/maxd. Модуль нереентерабелен — ровно как x86-64 оригинал.
//
// Регистры: huff_lengths и huff_codes держат состояние в x19-x28 и кадре,
// huff_pick_min меняет только x0-x11. Callee-saved на границе сохраняются,
// стек — точечными stp/ldp. Little-endian (AArch64 LE).
//
// Не перенесено в этом срезе (модуль 7а — только таблицы):
// count_tokens/build_clc/emit_block/deflate_dyn из huff.asm требуют len_base,
// dist_base и put_bits из deflate.asm (модуль 7б) — это следующий срез.

    .equ LIT_N,    286
    .equ DIST_N,   30
    .equ CLC_N,    19
    .equ MAX_BITS, 15
    .equ CLC_BITS, 7

    .section .rodata
    .align 4
    .global huff_cl_order
huff_cl_order:                       // порядок передачи длин кодов CLC
    .byte 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15
    .global huff_consts
huff_consts:                         // для make check-tables: сверка с huff.asm
    .word LIT_N
    .word DIST_N
    .word CLC_N
    .word MAX_BITS
    .word CLC_BITS

    .section .bss
    .align 6
huff_nfreq:     .space 1024 * 4      // частоты символов и узлов
huff_parent:    .space 1024 * 4
huff_order:     .space 320 * 4       // символы по возрастанию частоты
huff_next_code: .space 40 * 4
huff_n_syms:    .word 0
huff_node_base: .word 0
huff_nmade:     .word 0
huff_mia:       .word 0
huff_mib:       .word 0
huff_need:      .word 0
huff_maxd:      .word 0

    .text
    .align 4

// --- длины кодов по частотам ---
// Кадр (128 байт): [sp+0] первый узел слияния, [sp+8] второй,
// [sp+32] fp/lr, [sp+48..] x19-x28.
    .global huff_lengths
    .global huff_lengths_end
huff_lengths:
    sub     sp, sp, #128
    stp     x29, x30, [sp, #32]
    mov     x29, sp
    stp     x19, x20, [sp, #48]
    stp     x21, x22, [sp, #64]
    stp     x23, x24, [sp, #80]
    stp     x25, x26, [sp, #96]
    stp     x27, x28, [sp, #112]
    mov     x19, x0                  // частоты
    mov     w20, w1                  // число символов
    mov     w21, w2                  // предел бит
    mov     x22, x3                  // длины
    adrp    x23, huff_nfreq
    add     x23, x23, :lo12:huff_nfreq
    adrp    x24, huff_parent
    add     x24, x24, :lo12:huff_parent
    adrp    x25, huff_order
    add     x25, x25, :lo12:huff_order
    adrp    x9, huff_node_base
    add     x9, x9, :lo12:huff_node_base
    str     w20, [x9]                // узлы нумеруются с их числа
    mov     x9, #0
    mov     w26, #0                  // сколько символов с ненулевой частотой
.Lhl_copy:
    cmp     w9, w20
    b.hs    .Lhl_copied
    ldr     w10, [x19, x9, lsl #2]
    str     w10, [x23, x9, lsl #2]
    cbz     w10, .Lhl_cnext
    add     w26, w26, #1
.Lhl_cnext:
    add     x9, x9, #1
    b       .Lhl_copy
.Lhl_copied:
.Lhl_ensure:
    cmp     w26, #2
    b.hs    .Lhl_build
    mov     x9, #0
.Lhl_zero_scan:
    cmp     w9, w20
    b.hs    .Lhl_build
    ldr     w10, [x23, x9, lsl #2]
    cbnz    w10, .Lhl_zs_next
    mov     w10, #1                  // нулевая частота поднимается до 1
    str     w10, [x23, x9, lsl #2]
    add     w26, w26, #1
    b       .Lhl_ensure
.Lhl_zs_next:
    add     x9, x9, #1
    b       .Lhl_zero_scan

.Lhl_build:
    mov     x9, #0
    mov     x10, #0
.Lhl_gather:
    cmp     w9, w20
    b.hs    .Lhl_gathered
    ldr     w11, [x23, x9, lsl #2]
    cbz     w11, .Lhl_gnext
    str     w9, [x25, x10, lsl #2]
    add     w10, w10, #1
.Lhl_gnext:
    add     x9, x9, #1
    b       .Lhl_gather
.Lhl_gathered:
    mov     w27, w10                 // n_syms
    adrp    x11, huff_n_syms
    add     x11, x11, :lo12:huff_n_syms
    str     w27, [x11]
    adrp    x12, huff_nmade
    add     x12, x12, :lo12:huff_nmade
    str     wzr, [x12]

    // устойчивая сортировка вставкой по возрастанию частоты
    mov     x9, #1
.Lhl_sort_outer:
    cmp     w9, w27
    b.hs    .Lhl_sorted
    ldr     w11, [x25, x9, lsl #2]   // ключ: order[i]
    mov     w12, w9                  // j
.Lhl_sort_inner:
    cbz     w12, .Lhl_sort_place
    sub     w13, w12, #1
    ldr     w14, [x25, w13, uxtw #2] // order[j-1]
    ldr     w15, [x23, w14, uxtw #2] // его частота
    ldr     w16, [x23, w11, uxtw #2] // частота ключа
    cmp     w15, w16
    b.ls    .Lhl_sort_place
    str     w14, [x25, w12, uxtw #2]
    sub     w12, w12, #1
    b       .Lhl_sort_inner
.Lhl_sort_place:
    str     w11, [x25, w12, uxtw #2]
    add     w9, w9, #1
    b       .Lhl_sort_outer
.Lhl_sorted:

    mov     x9, #0
    mov     w12, #-1
.Lhl_ip:
    cmp     x9, #1024
    b.hs    .Lhl_ip_done
    str     w12, [x24, x9, lsl #2]   // parent = -1
    add     x9, x9, #1
    b       .Lhl_ip
.Lhl_ip_done:
    adrp    x9, huff_mia
    add     x9, x9, :lo12:huff_mia
    str     wzr, [x9]
    adrp    x10, huff_mib
    add     x10, x10, :lo12:huff_mib
    str     wzr, [x10]
    sub     w11, w27, #1
    adrp    x12, huff_need
    add     x12, x12, :lo12:huff_need
    str     w11, [x12]

.Lhl_merge:
    adrp    x9, huff_need
    add     x9, x9, :lo12:huff_need
    ldr     w13, [x9]
    cmp     w13, #0
    b.le    .Lhl_merged
    bl      huff_pick_min
    str     w0, [sp, #0]             // первый узел слияния
    bl      huff_pick_min
    str     w0, [sp, #8]             // второй узел слияния
    adrp    x9, huff_node_base
    add     x9, x9, :lo12:huff_node_base
    ldr     w10, [x9]
    adrp    x11, huff_nmade
    add     x11, x11, :lo12:huff_nmade
    ldr     w12, [x11]
    add     w10, w10, w12            // новый узел
    ldr     w13, [sp, #0]
    ldr     w14, [sp, #8]
    ldr     w15, [x23, w13, uxtw #2]
    ldr     w16, [x23, w14, uxtw #2]
    add     w15, w15, w16            // сумма частот (32 бита, как в x86-64)
    str     w15, [x23, w10, uxtw #2]
    str     w10, [x24, w13, uxtw #2] // parent[первый] = узел
    str     w10, [x24, w14, uxtw #2] // parent[второй] = узел
    add     w12, w12, #1
    str     w12, [x11]
    adrp    x9, huff_need
    add     x9, x9, :lo12:huff_need
    ldr     w13, [x9]
    sub     w13, w13, #1
    str     w13, [x9]
    b       .Lhl_merge
.Lhl_merged:

    // глубина символа — длина цепочки parent
    mov     x9, #0
.Lhl_depth:
    cmp     w9, w20
    b.hs    .Lhl_depth_done
    strb    wzr, [x22, x9]
    ldr     w10, [x23, x9, lsl #2]
    cbz     w10, .Lhl_dnext
    mov     w11, w9
    mov     w12, #0
.Lhl_walk:
    ldr     w13, [x24, w11, uxtw #2]
    cmn     w13, #1
    b.eq    .Lhl_walk_done
    add     w12, w12, #1
    mov     w11, w13
    b       .Lhl_walk
.Lhl_walk_done:
    strb    w12, [x22, x9]
.Lhl_dnext:
    add     x9, x9, #1
    b       .Lhl_depth
.Lhl_depth_done:

    adrp    x9, huff_maxd
    add     x9, x9, :lo12:huff_maxd
    str     wzr, [x9]
    mov     x10, #0
.Lhl_max:
    cmp     w10, w20
    b.hs    .Lhl_max_done
    ldrb    w11, [x22, x10]
    ldr     w12, [x9]
    cmp     w11, w12
    b.ls    .Lhl_mnext
    str     w11, [x9]
.Lhl_mnext:
    add     x10, x10, #1
    b       .Lhl_max
.Lhl_max_done:
    ldr     w11, [x9]
    cmp     w11, w21
    b.ls    .Lhl_ret
    // дерево глубже предела: частоты сжимаются вдвое и дерево строится заново
    mov     x10, #0
.Lhl_scale:
    cmp     w10, w20
    b.hs    .Lhl_build
    ldr     w12, [x23, x10, lsl #2]
    cmp     w12, #1
    b.ls    .Lhl_snext
    lsr     w12, w12, #1
    str     w12, [x23, x10, lsl #2]
.Lhl_snext:
    add     x10, x10, #1
    b       .Lhl_scale
.Lhl_ret:
    ldr     w0, [x9]                 // максимальная длина
    ldp     x27, x28, [sp, #112]
    ldp     x25, x26, [sp, #96]
    ldp     x23, x24, [sp, #80]
    ldp     x21, x22, [sp, #64]
    ldp     x19, x20, [sp, #48]
    ldp     x29, x30, [sp, #32]
    add     sp, sp, #128
    ret
huff_lengths_end:

// --- выбор наименьшего из двух очередей: листья order[mia] и узлы выше ---
// Состояние — в .bss (как в x86-64). Меняет x0-x11 и флаги.
    .global huff_pick_min
    .global huff_pick_min_end
huff_pick_min:
    adrp    x1, huff_mia
    add     x1, x1, :lo12:huff_mia
    ldr     w0, [x1]
    adrp    x2, huff_n_syms
    add     x2, x2, :lo12:huff_n_syms
    ldr     w3, [x2]
    cmp     w0, w3
    b.hs    .Lhpm_leaf_none
    adrp    x2, huff_order
    add     x2, x2, :lo12:huff_order
    ldr     w4, [x2, w0, uxtw #2]    // символ
    adrp    x2, huff_nfreq
    add     x2, x2, :lo12:huff_nfreq
    ldr     w5, [x2, w4, uxtw #2]    // его частота
    b       .Lhpm_leaf_have
.Lhpm_leaf_none:
    mov     w5, #-1                  // листьев нет: 0xFFFFFFFF несравнимо велик
.Lhpm_leaf_have:
    adrp    x6, huff_mib
    add     x6, x6, :lo12:huff_mib
    ldr     w7, [x6]
    adrp    x8, huff_nmade
    add     x8, x8, :lo12:huff_nmade
    ldr     w9, [x8]
    cmp     w7, w9
    b.hs    .Lhpm_node_none
    adrp    x9, huff_node_base
    add     x9, x9, :lo12:huff_node_base
    ldr     w10, [x9]
    add     w10, w10, w7
    adrp    x9, huff_nfreq
    add     x9, x9, :lo12:huff_nfreq
    ldr     w11, [x9, w10, uxtw #2]
    b       .Lhpm_node_have
.Lhpm_node_none:
    mov     w11, #-1
.Lhpm_node_have:
    cmp     w5, w11
    b.hi    .Lhpm_take_node
    // при равенстве частот (и когда узлов нет) берётся лист
    adrp    x1, huff_mia
    add     x1, x1, :lo12:huff_mia
    ldr     w0, [x1]
    adrp    x2, huff_order
    add     x2, x2, :lo12:huff_order
    ldr     w4, [x2, w0, uxtw #2]
    add     w3, w0, #1
    str     w3, [x1]
    mov     w0, w4
    ret
.Lhpm_take_node:
    adrp    x6, huff_mib
    add     x6, x6, :lo12:huff_mib
    ldr     w7, [x6]
    adrp    x8, huff_node_base
    add     x8, x8, :lo12:huff_node_base
    ldr     w9, [x8]
    add     w0, w9, w7
    add     w10, w7, #1
    str     w10, [x6]
    ret
huff_pick_min_end:

// --- канонические коды: счётчики длин, next_code, раздача кодов ---
// Меняет x0-x13 и флаги; стек не используется, callee-saved не трогаются.
    .global huff_codes
    .global huff_codes_end
huff_codes:
    mov     x4, x0                   // длины
    mov     w5, w1                   // число символов
    mov     x6, x2                   // коды
    mov     x7, x3                   // счётчики длин
    mov     x8, #0
.Lhc_zero:
    cmp     x8, #40
    b.hs    .Lhc_count
    str     wzr, [x7, x8, lsl #2]
    add     x8, x8, #1
    b       .Lhc_zero
.Lhc_count:
    mov     x8, #0
.Lhc_count_loop:
    cmp     w8, w5
    b.hs    .Lhc_next_code
    ldrb    w9, [x4, x8]
    cbz     w9, .Lhc_cn
    ldr     w10, [x7, w9, uxtw #2]
    add     w10, w10, #1
    str     w10, [x7, w9, uxtw #2]
.Lhc_cn:
    add     x8, x8, #1
    b       .Lhc_count_loop
.Lhc_next_code:
    adrp    x11, huff_next_code
    add     x11, x11, :lo12:huff_next_code
    str     wzr, [x11]
    mov     w12, #0                  // текущий код
    mov     x8, #1
.Lhc_nc_loop:
    cmp     x8, #32
    b.hs    .Lhc_assign
    sub     x13, x8, #1
    ldr     w14, [x7, w13, uxtw #2]  // число кодов предыдущей длины
    add     w12, w12, w14
    lsl     w12, w12, #1
    str     w12, [x11, w8, uxtw #2]
    add     x8, x8, #1
    b       .Lhc_nc_loop
.Lhc_assign:
    mov     x8, #0
.Lhc_assign_loop:
    cmp     w8, w5
    b.hs    .Lhc_done
    ldrb    w9, [x4, x8]
    cbz     w9, .Lhc_an
    ldr     w10, [x11, w9, uxtw #2]
    str     w10, [x6, x8, lsl #2]    // codes[i] = next_code[длина]
    add     w10, w10, #1
    str     w10, [x11, w9, uxtw #2]
.Lhc_an:
    add     x8, x8, #1
    b       .Lhc_assign_loop
.Lhc_done:
    ret
huff_codes_end:

    .section .note.GNU-stack,"",%progbits
