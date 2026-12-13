// Ссылки git и строка индекса объектов: имена, свободные файлы ссылок,
// packed-refs и разбор строк objects.idx.
// Слой работает только с буферами в памяти: системных вызовов и файлов нет,
// изменяемого состояния в .bss нет — каждая функция полностью определяется
// аргументами (перечисление packed-refs — курсором).
//
// Порт x86-64 ядра (src/refs.asm основного проекта), символы 1:1; возвраты —
// по порядку в x0, x1, x2, x3:
//   ref_name_valid:     x0 = имя, x1 = длина. x0 = 1 / 0. Правила — как
//                       check-refname_format без флагов: хотя бы один '/',
//                       компонент не начинается с '.', не кончается ".lock",
//                       нет "..", "@{", '*', управляющих байт, пробела, '~',
//                       '^', ':', '?', '[', '\\', имя не кончается '.', и имя
//                       не равно "@". Байты 128..255 разрешены, как у git.
//   ref_parse_loose:    x0 = содержимое файла ссылки, x1 = длина, x2 = буфер
//                       на 20 байт. x0 = 0 — не ссылка; 1 — буфер заполнен
//                       (40 hex, за которыми только концевые пробелы и
//                       переводы строк); 2 — символическая ссылка: x1 =
//                       указатель на имя цели после "ref:", x2 = длина.
//                       Как и parse_loose_ref_contents git, "ref:" без цели
//                       остаётся символической ссылкой с длиной 0; имя цели
//                       здесь не проверяется — это делает вызывающий.
//   ref_short_name:     x0 = полное имя, x1 = длина. x0 = указатель на
//                       последний компонент после '/', x1 = его длина;
//                       x0 = 0, если имя неверно или компонент пуст.
//   refs_next_packed:   x0 = содержимое packed-refs, x1 = длина, x2 = курсор
//                       (0 в первый раз). x0 = указатель на 40 hex, x1 =
//                       указатель на имя, x2 = длина имени, x3 = курсор
//                       следующего вызова; x0 = 0 — записей не осталось.
//                       Строки '#' и '^' и пустые строки пропускаются; строка
//                       без 40 hex, пробела и имени тоже пропускается.
//   refs_find_packed:   x0 = запрос {0: содержимое packed-refs, 8: длина,
//                       16: имя, 24: длина имени, 32: адрес результата
//                       {40 hex, имя, длина имени}}. x0 = 1 — запись найдена
//                       (результат заполнен); 0 — нет; -1 — пустой буфер или
//                       имя. Файл должен быть отсортирован по имени (git
//                       пишет это в шапке); двоичный поиск по границам строк,
//                       строки '#', '^' и пустые пропускаются.
//   odb_idx_parse_line: x0 = начало строки, x1 = конец данных. x0 = 0 —
//                       строка неверна; иначе x0 = указатель на 40 hex,
//                       x1 = тип (1..4), x2 = смещение, x3 = размер.
//                       Неверна: sha не 40 hex, нет пробелов между полями,
//                       число не десятичное или больше 2^64-1, тип вне 1..4,
//                       после размера не конец строки и не '\n'.
//
// Callee-saved (x19-x28, fp, lr) не изменяются; байты за пределами
// [вход, вход + длина) не читаются. Кадр стека — только у функций с вызовами
// (ref_parse_loose, ref_short_name, refs_find_packed).
//
// Таблицы (.rodata, байт в байт как в x86-64 ядре):
//   ref_disp[256]  — разряды символов имени как в refs.c git: 0 — обычный,
//                    1 — '/', 2 — '.', 3 — '{', 4 — запрещённый, 5 — '*'.
//                    Байты 128..255 в таблице git не заполнены и разрешены.
//   ref_hex[256]   — 1 для hex-символа, иначе 0.
//   ref_space[256] — 1 для пробела в смысле isspace git: '\t', '\n', '\r',
//                    ' ' (\v и \f у git — управляющие байты, не пробелы).
// Little-endian (AArch64 LE).

    .section .rodata
    .align 4

    .global ref_disp
    .global ref_hex
    .global ref_space

ref_disp:
    .byte 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4   // 0x00-0x0F
    .byte 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4, 4   // 0x10-0x1F
    .byte 4, 0, 0, 0, 0, 0, 0, 0, 0, 0, 5, 0, 0, 0, 2, 1   // 0x20-0x2F
    .byte 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 0, 0, 0, 0, 4   // 0x30-0x3F
    .byte 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0   // 0x40-0x4F
    .byte 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 4, 4, 0, 4, 0   // 0x50-0x5F
    .byte 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0   // 0x60-0x6F
    .byte 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 3, 0, 0, 4, 4   // 0x70-0x7F
    .zero 128                                              // 0x80-0xFF

ref_hex:
    .zero 48                                               // 0x00-0x2F
    .byte 1, 1, 1, 1, 1, 1, 1, 1, 1, 1                     // '0'-'9'
    .zero 7                                                // 0x3A-0x40
    .byte 1, 1, 1, 1, 1, 1                                 // 'A'-'F'
    .zero 26                                               // 0x47-0x60
    .byte 1, 1, 1, 1, 1, 1                                 // 'a'-'f'
    .zero 153                                              // 0x67-0xFF

ref_space:
    .zero 9                                                // 0x00-0x08
    .byte 1, 1, 0, 0, 1                                    // 0x09-0x0D
    .zero 18                                               // 0x0E-0x1F
    .byte 1                                                // 0x20
    .zero 223                                              // 0x21-0xFF

    .text
    .align 4

// Десятичное поле без знака: разбирает из x11 до x1, пишет в \reg.
// Переполнение 2^64-1 и пустое поле — переход на .Loip_bad. Предел лежит в
// x6 (его выставляет вызывающий), счётчик цифр — x7, символ — w5.
    .macro IDX_DECIMAL reg
    mov     \reg, xzr
    mov     x7, #0                   // число цифр
.Lid_loop\@:
    cmp     x11, x1
    b.hs    .Lid_end\@
    ldrb    w5, [x11]
    cmp     w5, #0x30                // '0'
    b.lo    .Lid_end\@
    cmp     w5, #0x39                // '9'
    b.hi    .Lid_end\@
    cmp     \reg, x6
    b.hi    .Loip_bad
    b.ne    .Lid_mul\@
    cmp     w5, #0x35                // 0x1999999999999999 * 10 + 5 = 2^64-1
    b.hi    .Loip_bad
.Lid_mul\@:
    mov     x8, #10
    mul     \reg, \reg, x8
    sub     w5, w5, #0x30
    add     \reg, \reg, x5
    add     x11, x11, #1
    add     x7, x7, #1
    b       .Lid_loop\@
.Lid_end\@:
    cbz     x7, .Loip_bad            // пустое поле
    .endm

// Имя ссылки по правилам check_refname_format без флагов: x0 = 1 / 0.
    .global ref_name_valid
    .global ref_name_valid_end

ref_name_valid:
    cbz     x1, .Lrnv_bad
    cmp     x1, #1
    b.ne    .Lrnv_init
    ldrb    w2, [x0]
    cmp     w2, #0x40                // '@'
    b.eq    .Lrnv_bad
.Lrnv_init:
    adrp    x5, ref_disp
    add     x5, x5, :lo12:ref_disp
    mov     x2, #0                   // позиция в имени
    mov     x3, #0                   // длина текущего компонента
    mov     x4, #0                   // встретился ли '/'
.Lrnv_loop:
    cmp     x2, x1
    b.hs    .Lrnv_end
    ldrb    w6, [x0, x2]
    ldrb    w6, [x5, x6]
    cmp     w6, #1
    b.eq    .Lrnv_slash
    cmp     w6, #2
    b.eq    .Lrnv_dot
    cmp     w6, #3
    b.eq    .Lrnv_lbrace
    cbnz    w6, .Lrnv_bad            // 4 — запрещённый, 5 — '*'
    b       .Lrnv_char
.Lrnv_dot:
    cbz     x3, .Lrnv_bad            // компонент начинается с '.'
    sub     x7, x2, #1
    ldrb    w6, [x0, x7]
    cmp     w6, #0x2E                // '.'
    b.eq    .Lrnv_bad                // в компоненте ".."
    b       .Lrnv_char
.Lrnv_lbrace:
    cbz     x3, .Lrnv_char
    sub     x7, x2, #1
    ldrb    w6, [x0, x7]
    cmp     w6, #0x40                // '@'
    b.eq    .Lrnv_bad                // в имени "@{"
    b       .Lrnv_char
.Lrnv_char:
    add     x3, x3, #1
    add     x2, x2, #1
    b       .Lrnv_loop
.Lrnv_slash:
    cbz     x3, .Lrnv_bad            // пустой компонент: "//", ведущий или хвостовой '/'
    cmp     x3, #5
    b.lo    .Lrnv_slash_next
    sub     x7, x2, #5
    ldrb    w6, [x0, x7]
    cmp     w6, #0x2E                // '.'
    b.ne    .Lrnv_slash_next
    add     x7, x0, x7
    ldr     w6, [x7, #1]
    mov     w8, #0x6F6C              // "lock"
    movk    w8, #0x6B63, lsl #16
    cmp     w6, w8
    b.eq    .Lrnv_bad                // компонент кончается на ".lock"
.Lrnv_slash_next:
    mov     x3, #0
    mov     x4, #1
    add     x2, x2, #1
    b       .Lrnv_loop
.Lrnv_end:
    cbz     x3, .Lrnv_bad            // хвостовой '/'
    cmp     x3, #5
    b.lo    .Lrnv_end_dot
    sub     x7, x1, #5
    ldrb    w6, [x0, x7]
    cmp     w6, #0x2E
    b.ne    .Lrnv_end_dot
    add     x7, x0, x7
    ldr     w6, [x7, #1]
    mov     w8, #0x6F6C
    movk    w8, #0x6B63, lsl #16
    cmp     w6, w8
    b.eq    .Lrnv_bad                // имя кончается на ".lock"
.Lrnv_end_dot:
    sub     x7, x1, #1
    ldrb    w6, [x0, x7]
    cmp     w6, #0x2E                // '.'
    b.eq    .Lrnv_bad                // имя кончается на '.'
    cbz     x4, .Lrnv_bad            // нет ни одного '/'
    mov     x0, #1
    ret
.Lrnv_bad:
    mov     x0, #0
    ret
ref_name_valid_end:

// Свободный файл ссылки: x0 = 0 / 1 / 2, как в контракте.
    .align 4
    .global ref_parse_loose
    .global ref_parse_loose_end

ref_parse_loose:
    stp     x29, x30, [sp, #-16]!
    adrp    x5, ref_space
    add     x5, x5, :lo12:ref_space
    mov     x6, x2                   // буфер на 20 байт
    mov     x4, x1                   // конец содержимого без хвостовых пробелов
.Lrpl_trim:
    cbz     x4, .Lrpl_bad
    sub     x7, x4, #1
    ldrb    w8, [x0, x7]
    ldrb    w8, [x5, x8]
    cbz     w8, .Lrpl_trim_done
    sub     x4, x4, #1
    b       .Lrpl_trim
.Lrpl_trim_done:
    cmp     x4, #4
    b.lo    .Lrpl_sha
    ldr     w8, [x0]
    mov     w9, #0x6572              // "ref:"
    movk    w9, #0x3A66, lsl #16
    cmp     w8, w9
    b.ne    .Lrpl_sha
    mov     x3, #4
.Lrpl_skip:
    cmp     x3, x4
    b.hs    .Lrpl_sym
    ldrb    w8, [x0, x3]
    ldrb    w8, [x5, x8]
    cbz     w8, .Lrpl_sym
    add     x3, x3, #1
    b       .Lrpl_skip
.Lrpl_sym:
    add     x1, x0, x3               // имя цели
    sub     x2, x4, x3               // его длина
    mov     x0, #2
    b       .Lrpl_ret
.Lrpl_sha:
    cmp     x4, #40
    b.ne    .Lrpl_bad
    mov     x1, x6                   // sha_hex_to_bin меняет только x0-x5
    bl      sha_hex_to_bin
    b       .Lrpl_ret
.Lrpl_bad:
    mov     x0, #0
.Lrpl_ret:
    ldp     x29, x30, [sp], #16
    ret
ref_parse_loose_end:

// Последний компонент полного имени: x0 = указатель, x1 = длина; 0 — имя неверно.
    .align 4
    .global ref_short_name
    .global ref_short_name_end

ref_short_name:
    stp     x29, x30, [sp, #-32]!
    stp     x19, x20, [sp, #16]
    mov     x19, x0
    mov     x20, x1
    bl      ref_name_valid
    cbz     x0, .Lrsn_bad
    mov     x2, #0
    mov     x3, #0                   // позиция последнего '/'
.Lrsn_loop:
    cmp     x2, x20
    b.hs    .Lrsn_found
    ldrb    w4, [x19, x2]
    cmp     w4, #0x2F                // '/'
    b.ne    .Lrsn_next
    mov     x3, x2
.Lrsn_next:
    add     x2, x2, #1
    b       .Lrsn_loop
.Lrsn_found:
    add     x0, x19, x3
    add     x0, x0, #1
    sub     x1, x20, x3
    sub     x1, x1, #1
    b       .Lrsn_ret
.Lrsn_bad:
    mov     x0, #0
    mov     x1, #0
.Lrsn_ret:
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #32      // кадр 32 байта: снимать столько же
    ret
ref_short_name_end:

// Следующая запись packed-refs: x0, x1, x2, x3 по контракту.
    .align 4
    .global refs_next_packed
    .global refs_next_packed_end

refs_next_packed:
    mov     x4, x0                   // начало содержимого
    add     x5, x0, x1               // конец содержимого
    mov     x6, x2                   // курсор
    cbnz    x6, .Lrnp_cursor
    mov     x6, x4                   // первый вызов: курсор 0 — начало
.Lrnp_cursor:
    adrp    x7, ref_hex
    add     x7, x7, :lo12:ref_hex
.Lrnp_check:
    cmp     x6, x5
    b.hs    .Lrnp_none
    mov     x8, x6
.Lrnp_eol:
    cmp     x8, x5
    b.hs    .Lrnp_eol_done
    ldrb    w10, [x8]
    cmp     w10, #10
    b.eq    .Lrnp_eol_done
    add     x8, x8, #1
    b       .Lrnp_eol
.Lrnp_eol_done:
    mov     x9, x8                   // курсор следующей строки
    cmp     x8, x5
    b.hs    .Lrnp_next
    add     x9, x9, #1
.Lrnp_next:
    cmp     x8, x6
    b.eq    .Lrnp_skip               // пустая строка
    ldrb    w10, [x6]
    cmp     w10, #0x23               // '#'
    b.eq    .Lrnp_skip
    cmp     w10, #0x5E               // '^'
    b.eq    .Lrnp_skip
    mov     x10, x8
    sub     x10, x10, x6
    cmp     x10, #42                 // 40 hex + пробел + имя
    b.lo    .Lrnp_skip
    mov     x11, #0
.Lrnp_hex:
    cmp     x11, #40
    b.hs    .Lrnp_hex_ok
    add     x12, x6, x11
    ldrb    w13, [x12]
    ldrb    w13, [x7, x13]
    cbz     w13, .Lrnp_skip
    add     x11, x11, #1
    b       .Lrnp_hex
.Lrnp_hex_ok:
    add     x12, x6, #40
    ldrb    w13, [x12]
    cmp     w13, #0x20               // ' '
    b.ne    .Lrnp_skip
    add     x1, x6, #41              // имя записи
    sub     x2, x8, x1               // его длина
    mov     x0, x6                   // 40 hex
    mov     x3, x9                   // курсор следующего вызова
    ret
.Lrnp_skip:
    mov     x6, x9
    b       .Lrnp_check
.Lrnp_none:
    mov     x0, #0
    mov     x3, x5
    ret
refs_next_packed_end:

// Ссылочная ли строка [x0, x1): w0 = 1 / 0. x19 = содержимое packed-refs.
// Подпрограмма, а не макрос: кадр refs_find_packed лежит на стеке и от bl не
// съезжает (в x86-64 макрос был нужен именно из-за сдвига rsp вызовом).
    .align 4
.Lrfp_line:
    mov     x2, x1
    sub     x2, x2, x0
    cmp     x2, #42
    b.lo    .Lrfp_line_no
    ldrb    w2, [x19, x0]
    cmp     w2, #0x23                // '#'
    b.eq    .Lrfp_line_no
    cmp     w2, #0x5E                // '^'
    b.eq    .Lrfp_line_no
    adrp    x2, ref_hex
    add     x2, x2, :lo12:ref_hex
    mov     x3, #0
.Lrfp_line_hex:
    add     x4, x0, x3
    ldrb    w5, [x19, x4]
    ldrb    w5, [x2, x5]
    cbz     w5, .Lrfp_line_no
    add     x3, x3, #1
    cmp     x3, #40
    b.lo    .Lrfp_line_hex
    add     x4, x0, #40
    ldrb    w5, [x19, x4]
    cmp     w5, #0x20                // ' '
    b.ne    .Lrfp_line_no
    mov     w0, #1
    ret
.Lrfp_line_no:
    mov     w0, #0
    ret

// Ссылка в отсортированном packed-refs за O(log N).
//
// x0 = запрос {0: содержимое packed-refs, 8: длина, 16: имя, 24: длина имени,
//               32: адрес результата {0: указатель на 40 hex, 8: указатель на
//               имя записи, 16: длина имени}}.
// x0 = 1 — найдено (результат заполнен); 0 — записи нет; -1 — неверный запрос
// (пустой буфер или пустое имя).
//
// Файл должен быть отсортирован по имени (git пишет это в шапке
// «# pack-refs with: … sorted»): двоичный поиск по байтовым границам строк,
// строки '#' и '^' и пустые пропускаются. Ветка «запись длиннее цели» уводит
// поиск влево ровно как в x86-64 ядре: на результат это не влияет (имя-цель —
// префикс, точного совпадения всё равно нет), только на путь поиска.
    .align 4
    .global refs_find_packed
    .global refs_find_packed_end

refs_find_packed:
    // Кадр: слоты lo/hi/start/end лежат ВЫШЕ сохранённых x29/x30 и x19-x23;
    // перепутать их нельзя — иначе epilogue вернётся по затрёртому адресу.
    // [sp+0] x29, [sp+8] x30, [sp+16] x19, [sp+24] x20, [sp+32] x21,
    // [sp+40] x22, [sp+48] x23, [sp+56] lo, [sp+64] hi, [sp+72] start,
    // [sp+80] end.
    stp     x29, x30, [sp, #-96]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    str     x23, [sp, #48]
    ldr     x19, [x0]                // содержимое packed-refs
    ldr     x20, [x0, #8]            // длина
    ldr     x21, [x0, #16]           // имя
    ldr     x22, [x0, #24]           // длина имени
    ldr     x23, [x0, #32]           // адрес результата
    cbz     x20, .Lrfp_bad           // пустой буфер
    cbz     x22, .Lrfp_bad           // пустое имя
    str     xzr, [sp, #56]           // lo — начало строки
    str     x20, [sp, #64]           // hi — граница интервала
.Lrfp_loop:
    ldr     x9, [sp, #56]
    ldr     x14, [sp, #64]
    cmp     x9, x14
    b.hs    .Lrfp_none               // интервал пуст — записи нет
    sub     x10, x14, x9             // середина интервала
    lsr     x10, x10, #1
    add     x10, x10, x9
    mov     x8, x10                  // начало строки, в которую попала середина
.Lrfp_back:
    ldr     x14, [sp, #56]
    cmp     x8, x14
    b.ls    .Lrfp_back_done
    sub     x11, x8, #1
    ldrb    w12, [x19, x11]
    cmp     w12, #10
    b.eq    .Lrfp_back_done
    sub     x8, x8, #1
    b       .Lrfp_back
.Lrfp_back_done:
    str     x8, [sp, #72]            // start
    mov     x9, x8
.Lrfp_fwd:
    ldr     x14, [sp, #64]
    cmp     x9, x14
    b.hs    .Lrfp_fwd_done
    ldrb    w12, [x19, x9]
    cmp     w12, #10
    b.eq    .Lrfp_fwd_done
    add     x9, x9, #1
    b       .Lrfp_fwd
.Lrfp_fwd_done:
    str     x9, [sp, #80]            // end (без '\n')
    mov     x0, x8
    mov     x1, x9
    bl      .Lrfp_line
    cbnz    w0, .Lrfp_cmp_line
    // не ссылочная. Строка '^' — разыменование: её имя у строки выше, поэтому
    // сравниваем предыдущую строку. Шапка '#' и мусор считаются «меньше».
    ldr     x8, [sp, #72]
    ldrb    w10, [x19, x8]
    cmp     w10, #0x5E               // '^'
    b.ne    .Lrfp_less
    ldr     x14, [sp, #56]
    cmp     x8, x14
    b.ls    .Lrfp_less               // отступать некуда
    sub     x9, x8, #1
.Lrfp_prev:
    ldr     x14, [sp, #56]
    cmp     x9, x14
    b.ls    .Lrfp_prev_done
    sub     x11, x9, #1
    ldrb    w12, [x19, x11]
    cmp     w12, #10
    b.eq    .Lrfp_prev_done
    sub     x9, x9, #1
    b       .Lrfp_prev
.Lrfp_prev_done:
    str     x9, [sp, #72]            // начало предыдущей строки
    sub     x10, x8, #1
    str     x10, [sp, #80]           // её конец (её '\n')
    mov     x0, x9
    mov     x1, x10
    bl      .Lrfp_line
    cbz     w0, .Lrfp_less
.Lrfp_cmp_line:
    ldr     x8, [sp, #72]
    add     x10, x19, x8
    add     x10, x10, #41            // имя записи
    ldr     x11, [sp, #80]
    sub     x11, x11, x8
    sub     x11, x11, #41            // длина имени записи
    mov     x12, #0
.Lrfp_cmp:
    cmp     x12, x22
    b.hs    .Lrfp_cmp_done           // имя-цель кончилось
    cmp     x12, x11
    b.hs    .Lrfp_less               // запись короче цели — она меньше
    add     x13, x10, x12
    ldrb    w14, [x13]
    add     x13, x21, x12
    ldrb    w15, [x13]
    cmp     w14, w15
    b.lo    .Lrfp_less
    b.hi    .Lrfp_greater
    add     x12, x12, #1
    b       .Lrfp_cmp
.Lrfp_cmp_done:
    cmp     x12, x11
    b.ne    .Lrfp_less
    // нашли
    ldr     x8, [sp, #72]
    add     x9, x19, x8
    str     x9, [x23, #0]            // 40 hex
    add     x9, x9, #41
    str     x9, [x23, #8]            // имя записи
    str     x11, [x23, #16]          // длина имени
    mov     x0, #1
    b       .Lrfp_ret
.Lrfp_less:
    ldr     x9, [sp, #80]
    add     x9, x9, #1
    str     x9, [sp, #56]            // lo = end + 1
    b       .Lrfp_loop
.Lrfp_greater:
    ldr     x9, [sp, #72]
    str     x9, [sp, #64]            // hi = start
    b       .Lrfp_loop
.Lrfp_none:
    mov     x0, #0
    b       .Lrfp_ret
.Lrfp_bad:
    mov     x0, #-1
.Lrfp_ret:
    ldr     x23, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #96
    ret
refs_find_packed_end:

// Строка objects.idx "<sha40> <тип> <смещение> <размер>": x0, x1, x2, x3.
    .align 4
    .global odb_idx_parse_line
    .global odb_idx_parse_line_end

odb_idx_parse_line:
    mov     x10, x0                  // начало строки и 40 hex
    add     x11, x0, #40
    cmp     x11, x1
    b.hi    .Loip_bad                // короче 40 байт
    adrp    x12, ref_hex
    add     x12, x12, :lo12:ref_hex
    mov     x13, #0
.Loip_hex:
    add     x14, x10, x13
    ldrb    w15, [x14]
    ldrb    w15, [x12, x15]
    cbz     w15, .Loip_bad           // sha не 40 hex
    add     x13, x13, #1
    cmp     x13, #40
    b.lo    .Loip_hex
    cmp     x11, x1
    b.hs    .Loip_bad                // нет пробела после sha
    ldrb    w15, [x11]
    cmp     w15, #0x20
    b.ne    .Loip_bad
    add     x11, x11, #1
    // предел поля: (2^64-1) / 10
    movz    x6, #0x9999
    movk    x6, #0x9999, lsl #16
    movk    x6, #0x9999, lsl #32
    movk    x6, #0x1999, lsl #48
    IDX_DECIMAL x9                   // тип
    cmp     x11, x1
    b.hs    .Loip_bad                // нет пробела после типа
    ldrb    w15, [x11]
    cmp     w15, #0x20
    b.ne    .Loip_bad
    add     x11, x11, #1
    IDX_DECIMAL x2                   // смещение
    cmp     x11, x1
    b.hs    .Loip_bad                // нет пробела после смещения
    ldrb    w15, [x11]
    cmp     w15, #0x20
    b.ne    .Loip_bad
    add     x11, x11, #1
    IDX_DECIMAL x3                   // размер
    cmp     x11, x1
    b.hs    .Loip_valid
    ldrb    w15, [x11]
    cmp     w15, #10
    b.ne    .Loip_bad                // после размера лишние байты
.Loip_valid:
    cmp     x9, #4
    b.hi    .Loip_bad                // тип вне 1..4
    cbz     x9, .Loip_bad
    mov     x1, x9                   // тип
    mov     x0, x10                  // 40 hex
    ret
.Loip_bad:
    mov     x0, #0
    mov     x1, #0
    ret
odb_idx_parse_line_end:

    .section .note.GNU-stack,"",%progbits