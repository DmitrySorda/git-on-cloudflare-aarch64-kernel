// Деревья, annotated tag и поиск по objects.idx: примитивы cat-file,
// mktree, show и ls-tree.
//
// Порт x86-64 ядра (src/odb.asm основного проекта), символы 1:1, контракты
// те же, регистры другие. Слой работает только с буферами в памяти:
// системных вызовов и файлов нет, изменяемого состояния в .bss нет — каждая
// функция полностью определяется аргументами (перечисление дерева —
// курсором). Выходные значения — по порядку x0, x1, x2, x3, x4, как в
// контракте x86-64.
//
//   tree_next_entry:    x0 = тело дерева, x1 = длина, x2 = курсор (0 в первый
//                       раз). x0 = указатель на имя, x1 = длина имени,
//                       x2 = режим, x3 = указатель на 20 байт SHA,
//                       x4 = курсор следующего вызова. x0 = 0 — записей не
//                       осталось; x0 = -1 — запись не по формату
//                       "режим SP имя NUL SHA". Режим — число, разобранное из
//                       восьмеричной записи, как strtoul(..., 8) у git
//                       ("100644" = 33188, "40000" = 16384). Пустое тело —
//                       дерево без записей (x0 = 0).
//   tree_find_entry:    x0 = тело дерева, x1 = длина, x2 = имя, x3 = длина
//                       имени. x0 = 1 — найдено: x1 = режим, x2 = указатель на
//                       20 байт SHA; 0 — не найдено; -1 — тело не дерево.
//                       Имя сравнивается побайтно, без нормализации.
//   tag_field:          x0 = тело annotated tag, x1 = длина, x2 = ключевое
//                       слово, x3 = его длина. x0 = указатель на значение,
//                       x1 = длина значения до конца строки; x0 = 0 — поля
//                       нет. Разбор идёт до первой пустой строки, ключевое
//                       слово — только в начале строки и только с одним
//                       пробелом-разделителем.
//   odb_idx_find:       x0 = содержимое objects.idx, x1 = длина, x2 = 40 hex.
//                       x0 = 1 — найдено: x1 = тип (1..4), x2 = смещение,
//                       x3 = размер; 0 — объекта нет; -1 — встретилась
//                       неверная строка (поиск прекращается).
//   odb_gitidx_find:    x0 = .idx пака (pack-format v2), x1 = длина,
//                       x2 = 20 байт ключа. x0 = 1 — найдено: x1 = смещение
//                       объекта в .pack (64 бита), x2 = 1, если смещение из
//                       таблицы больших смещений; 0 — ключа нет; -1 — данные
//                       не годятся. Проверки «не годятся»: длина меньше
//                       8 + 256*4 + 40; магия не "\377tOc"; версия не 2; длина
//                       меньше 1032 + 28*N + 40; fanout убывает; запись
//                       большой таблицы за концом файла. Поиск — двоичный по
//                       fanout и 20-байтным именам.
//   odb_gitidx_prefix_range: x0 = .idx v2, x1 = длина, x2 = префикс hex,
//                       x3 = длина префикса 4..40. x0 = 1 — диапазон найден:
//                       x1 = номер первого совпадающего имени, x2 = номер за
//                       последним, x3 = число совпадений; 0 — ни одного
//                       (все три 0); -1 — данные не годятся (все три 0).
//                       Два двоичных поиска (нижняя и верхняя граница),
//                       сравнение — по hex-символам префикса; нечётная
//                       длина — половина байта (старший nibble).
//   tag_target:         x0 = запрос {0: тело annotated tag, 8: длина,
//                       16: буфер на 20 байт}. x0 = 1 — в буфере двоичный SHA
//                       цели, x1 = тип цели (1 commit, 2 tree, 3 blob, 4 tag);
//                       0 — это не annotated tag или поля object/type нет или
//                       не разбираются (ровно 40 hex, ровно одно из имён
//                       commit/tree/blob/tag).
//   odb_shortest_unique: x0 = запрос {0: objects.idx, 8: длина, 16: 40 hex,
//                       24: адрес результата}. x0 = 1 — в результате длина
//                       кратчайшего однозначного префикса; 0 — объекта нет
//                       (результат 0); -1 — неверная строка (результат 0).
//                       Стартовая длина — правило git
//                       (msb(число строк) + 4) / 4, но не меньше 7.
//   odb_find_prefix:    x0 = запрос {0: idx, 8: длина, 16: префикс hex,
//                       24: длина префикса, 32: буфер на 20 байт}.
//                       x0 = 0 / 1 (буфер заполнен) / 2 (неоднозначно) / -1
//                       (неверная строка) / -2 (префикс короче 4 hex или не
//                       hex). Префикс длиннее 40 hex не совпадает ни с чем.
//   odb_prefix_candidates: x0 = запрос {0: ключи (20 байт × N по возрастанию),
//                       8: N, 16: префикс hex, 24: длина префикса 4..40,
//                       32: буфер результата (20 байт × M), 40: M}.
//                       x0 = сколько объектов начинаются с префикса; в буфер
//                       идут первые min(x0, M); -1 — пустой набор, длина вне
//                       4..40 или не hex.
//   odb_shortest_prefix: x0 = запрос {0: ключи, 8: N, 16: 40 hex,
//                       24: адрес результата}. x0 = 1 — найдено (длина в
//                       результате); 0 — объекта нет; -1 — пустой набор или
//                       не hex.
//   odb_resolve_deref:  x0 = запрос {0: idx, 8: длина idx, 16: таблица гнёзд,
//                       24: число бит n, 32: 40 hex, 40: буфер на 20 байт,
//                       48: предел шагов, 56: callback чтения тела, 64:
//                       контекст, 72: буфер тела тега, 80: вместимость}.
//                       x0 = 1 — в буфере двоичный SHA итогового объекта,
//                       x1 = его тип; 0 — объекта нет; -1 — неверные данные;
//                       -4 — тело тега не влезло во вместимость; -2 — предел
//                       шагов (цепочка длиннее или цикл); -3 — отказ
//                       callback'а.
//
// Порядок записей в дереве — как в файле: функции порядок не проверяют.
//
// Регистры: листовые (без call) — tree_next_entry, tag_field,
// odb_gitidx_find, odb_prefix_candidates, odb_shortest_prefix,
// odb_idx_line_chk; они меняют только x0-x18. Остальные открывают кадр и
// держат состояние в x19-x28 (callee-saved сохраняются на границе функций).
// Байты за пределами [вход, вход + длина) не читаются. Little-endian.

    .text
    .align 4

// Следующая запись дерева: x0, x1, x2, x3, x4 по контракту.
    .global tree_next_entry
    .global tree_next_entry_end

tree_next_entry:
    add     x10, x0, x1              // конец тела
    mov     x11, x2
    cbnz    x11, .Ltne_cursor
    mov     x11, x0                  // первый вызов: курсор 0 — начало тела
.Ltne_cursor:
    cmp     x11, x10
    b.hs    .Ltne_none               // записи кончились
    mov     x8, #0                   // режим
    mov     x9, #0                   // число восьмеричных цифр
.Ltne_mode:
    cmp     x11, x10
    b.hs    .Ltne_bad                // пробела до конца тела нет
    ldrb    w12, [x11]
    cmp     w12, #0x20
    b.eq    .Ltne_mode_end
    cmp     w12, #0x30
    b.lo    .Ltne_bad                // байт ниже '0' — не восьмеричная цифра
    cmp     w12, #0x37
    b.hi    .Ltne_bad                // '8', '9' и прочее — не octal
    lsl     x8, x8, #3
    sub     w12, w12, #0x30
    add     x8, x8, x12
    add     x9, x9, #1
    add     x11, x11, #1
    b       .Ltne_mode
.Ltne_mode_end:
    cbz     x9, .Ltne_bad            // пробел в начале записи: режима нет
    add     x13, x11, #1             // имя записи
    add     x11, x11, #1
.Ltne_name:
    cmp     x11, x10
    b.hs    .Ltne_bad                // NUL до конца тела нет
    ldrb    w12, [x11]
    cbz     w12, .Ltne_name_end
    add     x11, x11, #1
    b       .Ltne_name
.Ltne_name_end:
    sub     x1, x11, x13             // длина имени
    cbz     x1, .Ltne_bad            // пустое имя
    add     x11, x11, #1             // первый байт SHA
    add     x4, x11, #20             // курсор следующего вызова
    cmp     x4, x10
    b.hi    .Ltne_bad                // 20 байт SHA до конца тела нет
    mov     x3, x11
    mov     x0, x13
    mov     x2, x8
    ret
.Ltne_none:
    mov     x0, #0
    mov     x4, x10
    ret
.Ltne_bad:
    mov     x0, #-1
    mov     x4, x10
    ret
tree_next_entry_end:

// Запись дерева по имени: x0 = 1 / 0 / -1, x1 = режим, x2 = SHA.
    .align 4
    .global tree_find_entry
    .global tree_find_entry_end

tree_find_entry:
    stp     x29, x30, [sp, #-64]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    mov     x19, x0                  // тело
    mov     x20, x1                  // длина
    mov     x21, x2                  // имя
    mov     x22, x3                  // длина имени
    mov     x23, #0                  // курсор: 0 — первый вызов
.Ltfe_loop:
    mov     x0, x19
    mov     x1, x20
    mov     x2, x23
    bl      tree_next_entry
    mov     x23, x4
    cmp     x0, #-1
    b.eq    .Ltfe_bad
    cbz     x0, .Ltfe_none
    cmp     x1, x22                  // длины имён не равны — имя не то
    b.ne    .Ltfe_loop
    mov     x9, #0
.Ltfe_cmp:
    cmp     x9, x1
    b.hs    .Ltfe_found
    ldrb    w10, [x0, x9]
    ldrb    w11, [x21, x9]
    cmp     w10, w11
    b.ne    .Ltfe_loop
    add     x9, x9, #1
    b       .Ltfe_cmp
.Ltfe_found:
    mov     x9, x2                   // режим
    mov     x10, x3                  // SHA
    mov     x0, #1
    mov     x1, x9
    mov     x2, x10
    b       .Ltfe_ret
.Ltfe_none:
    mov     x0, #0
    b       .Ltfe_ret
.Ltfe_bad:
    mov     x0, #-1
.Ltfe_ret:
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #64
    ret
tree_find_entry_end:

// Поле annotated tag: x0 = значение (0 — нет), x1 = длина значения.
    .align 4
    .global tag_field
    .global tag_field_end

tag_field:
    add     x10, x0, x1              // конец тела
    mov     x11, x0                  // начало текущей строки
    mov     x9, x3                   // длина ключевого слова
.Ltgf_line:
    cmp     x11, x10
    b.hs    .Ltgf_none               // тела кончились
    mov     x12, x11
.Ltgf_eol:
    cmp     x12, x10
    b.hs    .Ltgf_eol_end
    ldrb    w13, [x12]
    cmp     w13, #10
    b.eq    .Ltgf_eol_end
    add     x12, x12, #1
    b       .Ltgf_eol
.Ltgf_eol_end:
    sub     x13, x12, x11            // длина строки без '\n'
    cbz     x13, .Ltgf_none          // пустая строка: заголовки кончились
    cmp     x13, x9
    b.ls    .Ltgf_skip               // короче "ключевое слово + пробел"
    mov     x14, #0
.Ltgf_kw:
    cmp     x14, x9
    b.hs    .Ltgf_kw_end
    ldrb    w15, [x11, x14]
    ldrb    w16, [x2, x14]
    cmp     w15, w16
    b.ne    .Ltgf_skip               // строка начинается с другого слова
    add     x14, x14, #1
    b       .Ltgf_kw
.Ltgf_kw_end:
    ldrb    w15, [x11, x9]
    cmp     w15, #0x20
    b.ne    .Ltgf_skip               // за словом не пробел
    add     x0, x11, x9
    add     x0, x0, #1               // значение
    sub     x1, x12, x0              // длина значения до конца строки
    ret
.Ltgf_skip:
    mov     x11, x12
    cmp     x11, x10
    b.hs    .Ltgf_none
    add     x11, x11, #1             // через '\n'
    b       .Ltgf_line
.Ltgf_none:
    mov     x0, #0
    mov     x1, #0
    ret
tag_field_end:

// Поиск 40 hex в objects.idx: x0 = 1 / 0 / -1, поля — в x1, x2, x3.
    .align 4
    .global odb_idx_find
    .global odb_idx_find_end

odb_idx_find:
    stp     x29, x30, [sp, #-48]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    mov     x19, x0                  // начало данных
    add     x20, x0, x1              // конец данных
    mov     x21, x2                  // 40 hex запроса
    mov     x22, x19                 // позиция текущей строки
.Loif_loop:
    cmp     x22, x20
    b.hs    .Loif_none               // строк не осталось
    mov     x0, x22
    mov     x1, x20
    bl      odb_idx_parse_line
    cbz     x0, .Loif_bad            // неверная строка прекращает поиск
    mov     x9, #0
.Loif_cmp:
    cmp     x9, #40
    b.hs    .Loif_found
    ldrb    w10, [x0, x9]
    ldrb    w11, [x21, x9]
    cmp     w10, w11
    b.ne    .Loif_next
    add     x9, x9, #1
    b       .Loif_cmp
.Loif_next:
    mov     x9, x22                  // до '\n' или до конца данных
.Loif_eol:
    cmp     x9, x20
    b.hs    .Loif_eol_end
    ldrb    w10, [x9]
    cmp     w10, #10
    b.eq    .Loif_eol_end
    add     x9, x9, #1
    b       .Loif_eol
.Loif_eol_end:
    cmp     x9, x20
    b.hs    .Loif_store              // '\n' нет: строка была последней
    add     x9, x9, #1
.Loif_store:
    mov     x22, x9
    b       .Loif_loop
.Loif_found:
    mov     x0, #1
    b       .Loif_ret
.Loif_none:
    mov     x0, #0
    b       .Loif_ret
.Loif_bad:
    mov     x0, #-1
.Loif_ret:
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #48
    ret
odb_idx_find_end:

    .text
    .align 4
// Поиск в .idx v2 пака: x0 = 1 / 0 / -1, x1 = смещение, x2 = большой ли.
// Раскладка v2 (pack-format): 8 байт магии и версии, fanout 256*4, N имён по
// 20, N CRC по 4, N смещений по 4 (старший бит — «смотри таблицу больших
// смещений») и, если есть, записи по 8; за ними 40 байт трейлера.
// Листовая: стек не трогает, меняет только x0-x18.
    .equ GITIDX_HEAD,  1032          // 8 (магия, версия) + 256*4 (fanout)
    .equ GITIDX_TRAIL, 40            // SHA пака и SHA индекса
    .equ GITIDX_NAMES, 1032          // таблица имён начинается сразу за fanout
    .equ GITIDX_REC,   28            // 20 (имя) + 4 (CRC) + 4 (смещение)
    .align 4
    .global odb_gitidx_find
    .global odb_gitidx_find_end

odb_gitidx_find:
    cmp     x1, #GITIDX_HEAD + GITIDX_TRAIL
    b.lo    .Logif_bad               // короче шапки с трейлером
    ldr     w3, [x0]
    movz    w4, #0x74FF
    movk    w4, #0x634F, lsl #16     // магия "\377tOc"
    cmp     w3, w4
    b.ne    .Logif_bad
    ldr     w5, [x0, #4]
    rev     w5, w5                   // версия big-endian
    cmp     w5, #2
    b.ne    .Logif_bad               // версия не 2
    ldr     w6, [x0, #GITIDX_HEAD - 4] // fanout[255] = N
    rev     w6, w6
    mov     x7, x6
    mov     x8, #GITIDX_REC
    mul     x7, x7, x8
    add     x7, x7, #GITIDX_HEAD + GITIDX_TRAIL
    cmp     x7, x1
    b.hi    .Logif_bad               // длины меньше fanout + N*28 + трейлер
    ldr     w9, [x0, #8]
    rev     w9, w9                   // fanout[0]
    mov     x10, #1
.Logif_fan:
    cmp     x10, #256
    b.hs    .Logif_range
    add     x11, x0, x10, lsl #2
    ldr     w11, [x11, #8]
    rev     w11, w11
    cmp     x11, x9
    b.lo    .Logif_bad               // fanout убывает
    mov     x9, x11
    add     x10, x10, #1
    b       .Logif_fan
.Logif_range:
    ldrb    w10, [x2]                // первый байт ключа
    cbz     w10, .Logif_lo0
    sub     x11, x10, #1
    add     x11, x0, x11, lsl #2
    ldr     w12, [x11, #8]
    rev     w12, w12                 // lo = fanout[байт-1]
    b       .Logif_hi
.Logif_lo0:
    mov     x12, #0                  // байт 0x00: lo = 0
.Logif_hi:
    add     x11, x0, x10, lsl #2
    ldr     w13, [x11, #8]
    rev     w13, w13                 // hi = fanout[байт]
.Logif_loop:
    cmp     x12, x13
    b.hs    .Logif_none              // диапазон пуст: ключа нет
    sub     x14, x13, x12
    lsr     x14, x14, #1
    add     x14, x14, x12            // середина диапазона
    mov     x15, #20
    mul     x15, x14, x15
    add     x15, x0, x15
    add     x15, x15, #GITIDX_NAMES  // имя по середине
    mov     x16, #0
.Logif_cmp:
    cmp     x16, #20
    b.hs    .Logif_hit               // 20 байт совпали
    ldrb    w17, [x15, x16]
    ldrb    w3, [x2, x16]
    cmp     w17, w3
    b.lo    .Logif_less              // имя меньше ключа
    b.hi    .Logif_greater           // имя больше ключа
    add     x16, x16, #1
    b       .Logif_cmp
.Logif_less:
    add     x12, x14, #1             // искать правее
    b       .Logif_loop
.Logif_greater:
    mov     x13, x14                 // искать левее
    b       .Logif_loop
.Logif_hit:
    ldr     w6, [x0, #GITIDX_HEAD - 4] // N — для адресов таблиц за именами
    rev     w6, w6
    mov     x7, x6
    mov     x8, #24                  // 20 (имена) + 4 (CRC) на запись
    mul     x7, x7, x8
    add     x7, x0, x7
    add     x7, x7, #GITIDX_NAMES    // таблица 32-битных смещений
    ldr     w8, [x7, x14, lsl #2]
    rev     w8, w8
    tbnz    w8, #31, .Logif_large    // старший бит: смещение в большой таблице
    mov     x1, x8                   // смещение в .pack
    mov     x2, #0                   // не из большой таблицы
    mov     x0, #1
    ret
.Logif_large:
    and     x9, x8, #0x7FFFFFFF      // номер записи большой таблицы
    mov     x10, x6
    mov     x11, #GITIDX_REC
    mul     x10, x10, x11
    add     x10, x10, #GITIDX_HEAD + 8 + GITIDX_TRAIL
    add     x10, x10, x9, lsl #3
    cmp     x10, x1
    b.hi    .Logif_bad               // большая таблица за границей файла
    add     x7, x7, x6, lsl #2       // начало таблицы больших смещений
    add     x7, x7, x9, lsl #3
    ldr     x7, [x7]                 // 8 байт big-endian
    rev     x7, x7
    mov     x1, x7
    mov     x2, #1                   // смещение из большой таблицы
    mov     x0, #1
    ret
.Logif_none:
    mov     x0, #0
    ret
.Logif_bad:
    mov     x0, #-1
    ret
odb_gitidx_find_end:

// Диапазон имён .idx v2 по префиксу SHA: x0 = 1 / 0 / -1, x1 = первый,
// x2 = за последним, x3 = число совпадений. Два двоичных поиска.
    .align 4
    .global odb_gitidx_prefix_range
    .global odb_gitidx_prefix_range_end

odb_gitidx_prefix_range:
    stp     x29, x30, [sp, #-96]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    stp     x25, x26, [sp, #64]
    stp     x27, x28, [sp, #80]
    // префикс: длина 4..40 hex и только hex-символы
    cmp     x3, #4
    b.lo    .Logipr_bad              // короче минимального сокращения git
    cmp     x3, #40
    b.hi    .Logipr_bad              // длиннее полного имени
    mov     x9, #0
.Logipr_hex:
    cmp     x9, x3
    b.hs    .Logipr_head
    ldrb    w10, [x2, x9]
    sub     w11, w10, #0x30
    cmp     w11, #9
    b.ls    .Logipr_hex_next         // '0'..'9'
    orr     w10, w10, #0x20          // 'A'..'F' → 'a'..'f'
    sub     w10, w10, #0x61
    cmp     w10, #5
    b.hi    .Logipr_bad              // не hex-символ
.Logipr_hex_next:
    add     x9, x9, #1
    b       .Logipr_hex
.Logipr_head:
    mov     x19, x0                  // база .idx
    mov     x20, x1                  // длина
    mov     x21, x2                  // префикс hex
    mov     x22, x3                  // длина префикса в hex
    // проверки файла — те же, что у odb_gitidx_find
    cmp     x20, #GITIDX_HEAD + GITIDX_TRAIL
    b.lo    .Logipr_bad
    ldr     w9, [x19]
    movz    w10, #0x74FF
    movk    w10, #0x634F, lsl #16
    cmp     w9, w10
    b.ne    .Logipr_bad
    ldr     w9, [x19, #4]
    rev     w9, w9
    cmp     w9, #2
    b.ne    .Logipr_bad
    ldr     w9, [x19, #GITIDX_HEAD - 4] // fanout[255] = N
    rev     w9, w9
    mov     x23, x9                  // N
    mov     x10, #GITIDX_REC
    mul     x10, x9, x10
    add     x10, x10, #GITIDX_HEAD + GITIDX_TRAIL
    cmp     x10, x20
    b.hi    .Logipr_bad
    ldr     w11, [x19, #8]
    rev     w11, w11                 // fanout[0]
    mov     x12, #1
.Logipr_fan:
    cmp     x12, #256
    b.hs    .Logipr_first
    add     x13, x19, x12, lsl #2
    ldr     w13, [x13, #8]
    rev     w13, w13
    cmp     x13, x11
    b.lo    .Logipr_bad              // fanout убывает
    mov     x11, x13
    add     x12, x12, #1
    b       .Logipr_fan
.Logipr_first:
    and     x9, x22, #-2             // конец области полных пар
    add     x25, x21, x9             // начало + 2*floor(длина/2)
    ldrb    w0, [x21]
    bl      .Logipr_nib
    lsl     w9, w0, #4
    ldrb    w0, [x21, #1]
    bl      .Logipr_nib
    orr     w9, w9, w0               // первый байт префикса
    cbz     w9, .Logipr_lo0
    sub     x11, x9, #1
    add     x11, x19, x11, lsl #2
    ldr     w12, [x11, #8]
    rev     w12, w12                 // lo
    b       .Logipr_hi0
.Logipr_lo0:
    mov     x12, #0                  // байт 0x00: lo = 0
.Logipr_hi0:
    add     x11, x19, x9, lsl #2
    ldr     w13, [x11, #8]
    rev     w13, w13                 // hi
    mov     x27, x13                 // hi0 переживёт первый поиск
    // нижняя граница: первое имя не меньше префикса
.Logipr_lower:
    cmp     x12, x13
    b.hs    .Logipr_lower_done
    add     x14, x12, x13
    lsr     x14, x14, #1             // середина окна
    mov     x15, #20
    mul     x15, x14, x15
    add     x26, x19, x15
    add     x26, x26, #GITIDX_NAMES
    bl      .Logipr_cmpname
    cmp     w18, #1
    b.eq    .Logipr_l_less           // имя меньше префикса: искать правее
    mov     x13, x14                 // имя не меньше: граница не правее середины
    b       .Logipr_lower
.Logipr_l_less:
    add     x12, x14, #1
    b       .Logipr_lower
.Logipr_lower_done:
    mov     x28, x12                 // нижняя граница (её и вернём)
    mov     x13, x27                 // окно верхнего поиска: [граница, hi0)
    // верхняя граница: первое имя больше префикса
.Logipr_upper:
    cmp     x12, x13
    b.hs    .Logipr_upper_done
    add     x14, x12, x13
    lsr     x14, x14, #1
    mov     x15, #20
    mul     x15, x14, x15
    add     x26, x19, x15
    add     x26, x26, #GITIDX_NAMES
    bl      .Logipr_cmpname
    cmp     w18, #2
    b.eq    .Logipr_u_high           // имя больше префикса
    add     x12, x14, #1             // имя не больше: искать правее
    b       .Logipr_upper
.Logipr_u_high:
    mov     x13, x14
    b       .Logipr_upper
.Logipr_upper_done:
    mov     x1, x28                  // первое совпадающее имя
    mov     x2, x13                  // номер за последним
    sub     x3, x13, x28             // число совпадений
    cbz     x3, .Logipr_none
    mov     x0, #1
    b       .Logipr_ret
.Logipr_none:
    mov     x1, #0
    mov     x2, #0
    mov     x3, #0
    mov     x0, #0
    b       .Logipr_ret
.Logipr_bad:
    mov     x1, #0
    mov     x2, #0
    mov     x3, #0
    mov     x0, #-1
.Logipr_ret:
    ldp     x27, x28, [sp, #80]
    ldp     x25, x26, [sp, #64]
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #96
    ret

// .Logipr_nib: w0 = hex-символ -> w0 = значение 0..15. Символ заведомо hex.
.Logipr_nib:
    orr     w0, w0, #0x20
    sub     w0, w0, #0x30
    cmp     w0, #9
    b.ls    .Logipr_nib_ret
    sub     w0, w0, #0x27            // 'a' - '0' - 10
.Logipr_nib_ret:
    ret

// .Logipr_cmpname: сравнение имени .idx (x26, 20 байт) с префиксом.
// Вход: x22 = длина префикса в hex, x25 = начало + 2*floor(длина/2),
// x21 = префикс. Выход: w18 = 0 — первые символы совпали, 1 — имя меньше
// префикса, 2 — имя больше. Меняет x0, x9, x10, x11, x12, x26.
.Logipr_cmpname:
    stp     x29, x30, [sp, #-16]!    // lr: внутри зовётся .Logipr_nib
    and     x9, x22, #-2
    sub     x10, x25, x9             // курсор hex: начало полных пар
.Logipr_cmp_pair:
    cmp     x10, x25
    b.hs    .Logipr_cmp_tail
    ldrb    w0, [x10]
    bl      .Logipr_nib
    lsl     w11, w0, #4
    ldrb    w0, [x10, #1]
    bl      .Logipr_nib
    orr     w11, w11, w0             // ожидаемый байт имени
    ldrb    w16, [x26]
    cmp     w16, w11
    b.lo    .Logipr_cmp_less         // байт имени меньше — имя меньше
    b.hi    .Logipr_cmp_greater      // байт имени больше — имя больше
    add     x26, x26, #1
    add     x10, x10, #2
    b       .Logipr_cmp_pair
.Logipr_cmp_tail:
    tbz     x22, #0, .Logipr_cmp_eq  // чётная длина: все байты совпали
    ldrb    w0, [x10]                // непарный последний hex-символ
    bl      .Logipr_nib
    lsl     w11, w0, #4              // ожидаемый старший nibble: 0x00..0xF0
    ldrb    w16, [x26]
    cmp     w16, w11
    b.lo    .Logipr_cmp_less         // nibble имени меньше
    add     w11, w11, #0x10
    cmp     w16, w11
    b.hs    .Logipr_cmp_greater      // nibble имени больше
.Logipr_cmp_eq:
    mov     w18, #0
    b       .Logipr_cmp_ret
.Logipr_cmp_less:
    mov     w18, #1
    b       .Logipr_cmp_ret
.Logipr_cmp_greater:
    mov     w18, #2
.Logipr_cmp_ret:
    ldp     x29, x30, [sp], #16
    ret
odb_gitidx_prefix_range_end:

// Цель annotated tag: x0 = 1 / 0, x1 = тип цели 1..4.
    .align 4
    .global tag_target
    .global tag_target_end

tag_target:
    stp     x29, x30, [sp, #-64]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    mov     x19, x0
    ldr     x20, [x19]               // тело тега
    ldr     x21, [x19, #8]           // длина
    ldr     x22, [x19, #16]          // буфер на 20 байт
    mov     x0, x20
    mov     x1, x21
    adrp    x2, odb_tagk_object
    add     x2, x2, :lo12:odb_tagk_object
    mov     x3, #6
    bl      tag_field
    cbz     x0, .Ltt_bad             // строки object нет
    cmp     x1, #40
    b.ne    .Ltt_bad                 // не ровно 40 hex до конца строки
    mov     x23, x0                  // 40 hex цели
    mov     x0, x20
    mov     x1, x21
    adrp    x2, odb_tagk_type
    add     x2, x2, :lo12:odb_tagk_type
    mov     x3, #4
    bl      tag_field
    cbz     x0, .Ltt_bad             // строки type нет
    cmp     x1, #6
    b.eq    .Ltt_commit
    cmp     x1, #4
    b.eq    .Ltt_short
    cmp     x1, #3
    b.eq    .Ltt_tag
    b       .Ltt_bad                 // имя типа другой длины
.Ltt_commit:
    ldr     w9, [x0]
    movz    w10, #0x6F63             // "comm"
    movk    w10, #0x6D6D, lsl #16
    cmp     w9, w10
    b.ne    .Ltt_bad
    ldrh    w9, [x0, #4]
    movz    w10, #0x7469             // "it"
    cmp     w9, w10
    b.ne    .Ltt_bad
    mov     x24, #1
    b       .Ltt_sha
.Ltt_short:
    ldr     w9, [x0]
    movz    w10, #0x7274             // "tre"
    movk    w10, #0x6565, lsl #16    // "tree"
    cmp     w9, w10
    b.eq    .Ltt_tree
    movz    w10, #0x6C62             // "blo"
    movk    w10, #0x626F, lsl #16    // "blob"
    cmp     w9, w10
    b.ne    .Ltt_bad
    mov     x24, #3
    b       .Ltt_sha
.Ltt_tree:
    mov     x24, #2
    b       .Ltt_sha
.Ltt_tag:
    ldrh    w9, [x0]
    movz    w10, #0x6174             // "ta"
    cmp     w9, w10
    b.ne    .Ltt_bad
    ldrb    w9, [x0, #2]
    cmp     w9, #0x67                // 'g'
    b.ne    .Ltt_bad
    mov     x24, #4
.Ltt_sha:
    mov     x0, x23
    mov     x1, x22
    bl      sha_hex_to_bin
    cbz     x0, .Ltt_bad             // в строке object не 40 hex
    mov     x0, #1
    mov     x1, x24
    b       .Ltt_ret
.Ltt_bad:
    mov     x0, #0
    mov     x1, #0
.Ltt_ret:
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #64
    ret
tag_target_end:

// Проверка строки objects.idx и начало следующей: x0 = начало строки,
// x1 = конец данных. x0 = начало следующей строки (за '\n' или конец
// данных), 0 — строка неверна. Те же правила, что у odb_idx_parse_line, но
// поля не переводятся в числа. Меняет x0, x9-x13; стек не трогает.
odb_idx_line_chk:
    add     x10, x0, #40
    cmp     x10, x1
    b.hi    .Loilc_bad               // короче 40 байт
    adrp    x11, odb_hex_tab
    add     x11, x11, :lo12:odb_hex_tab
    mov     x9, #0
.Loilc_hex:
    ldrb    w12, [x0, x9]
    ldrb    w12, [x11, x12]
    cbz     w12, .Loilc_bad          // sha не 40 hex
    add     x9, x9, #1
    cmp     x9, #40
    b.lo    .Loilc_hex
    cmp     x10, x1
    b.hs    .Loilc_bad               // нет пробела после sha
    ldrb    w12, [x10]
    cmp     w12, #0x20
    b.ne    .Loilc_bad
    add     x10, x10, #1
    mov     x9, #1                   // номер десятичного поля
.Loilc_field:
    mov     x12, #0                  // число цифр
    mov     x13, #0                  // значение
.Loilc_digit:
    cmp     x10, x1
    b.hs    .Loilc_digits_done
    ldrb    w14, [x10]
    cmp     w14, #0x30
    b.lo    .Loilc_digits_done
    cmp     w14, #0x39
    b.hi    .Loilc_digits_done
    movz    x15, #0x9999
    movk    x15, #0x9999, lsl #16
    movk    x15, #0x9999, lsl #32
    movk    x15, #0x1999, lsl #48    // (2^64-1) / 10
    cmp     x13, x15
    b.hi    .Loilc_bad               // число больше 2^64-1
    b.ne    .Loilc_mul
    cmp     w14, #0x35               // 0x1999999999999999*10+5 = 2^64-1
    b.hi    .Loilc_bad
.Loilc_mul:
    mov     x16, #10
    mul     x13, x13, x16
    sub     w14, w14, #0x30
    add     x13, x13, x14
    add     x12, x12, #1
    add     x10, x10, #1
    b       .Loilc_digit
.Loilc_digits_done:
    cbz     x12, .Loilc_bad          // пустое поле
    cmp     x9, #1
    b.ne    .Loilc_after_type
    cbz     x13, .Loilc_bad          // тип 0 вне 1..4
    cmp     x13, #4
    b.hi    .Loilc_bad               // тип вне 1..4
.Loilc_after_type:
    cmp     x9, #3
    b.eq    .Loilc_end
    cmp     x10, x1
    b.hs    .Loilc_bad               // нет пробела после поля
    ldrb    w14, [x10]
    cmp     w14, #0x20
    b.ne    .Loilc_bad
    add     x10, x10, #1
    add     x9, x9, #1
    b       .Loilc_field
.Loilc_end:
    cmp     x10, x1
    b.hs    .Loilc_last              // строка была последней
    ldrb    w14, [x10]
    cmp     w14, #10
    b.ne    .Loilc_bad               // после размера лишние байты
    add     x0, x10, #1              // начало следующей строки
    ret
.Loilc_last:
    mov     x0, x1                   // '\n' нет: данные кончились
    ret
.Loilc_bad:
    mov     x0, #0
    ret
odb_idx_line_chk_end:
// Кратчайший однозначный префикс: x0 = 1 / 0 / -1, длина — в результате.
// Кадр: [0] LCP, [8] найден, [16] следующая строка.
    .align 4
    .global odb_shortest_unique
    .global odb_shortest_unique_end

odb_shortest_unique:
    stp     x29, x30, [sp, #-96]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    stp     x25, x26, [sp, #64]
    stp     x27, x28, [sp, #80]
    sub     sp, sp, #32
    ldr     x19, [x0]                // начало индекса
    mov     x20, x19
    ldr     x9, [x0, #8]
    add     x20, x20, x9             // конец данных
    ldr     x21, [x0, #16]           // 40 hex запроса
    ldr     x22, [x0, #24]           // адрес результата
    str     xzr, [sp, #0]
    str     xzr, [sp, #8]
    mov     x23, #0                  // строк индекса
    mov     x24, x19                 // начало текущей строки
.Lus_line:
    cmp     x24, x20
    b.hs    .Lus_scan_done
    mov     x0, x24
    mov     x1, x20
    bl      odb_idx_line_chk
    cbz     x0, .Lus_bad             // неверная строка индекса
    str     x0, [sp, #16]
    mov     x9, #0
.Lus_cmp:
    ldrb    w10, [x24, x9]
    orr     w10, w10, #0x20          // 'A'-'F' считаем как строчные
    ldrb    w11, [x21, x9]
    orr     w11, w11, #0x20
    cmp     w10, w11
    b.ne    .Lus_diff
    add     x9, x9, #1
    cmp     x9, #40
    b.lo    .Lus_cmp
    mov     x10, #1
    str     x10, [sp, #8]            // объект запроса найден
    b       .Lus_next
.Lus_diff:
    ldr     x10, [sp, #0]
    cmp     x9, x10
    b.ls    .Lus_next
    str     x9, [sp, #0]             // общий префикс с другим объектом
.Lus_next:
    ldr     x24, [sp, #16]
    add     x23, x23, #1
    b       .Lus_line
.Lus_scan_done:
    ldr     x9, [sp, #8]
    cbz     x9, .Lus_none            // объекта нет
    clz     x9, x23                  // msb(числа объектов); x23 >= 1
    mov     x10, #63
    sub     x9, x10, x9
    add     x9, x9, #4
    lsr     x9, x9, #2               // (msb + 1 + 3) / 4 — стартовая длина git
    cmp     x9, #7
    b.hs    .Lus_floor_done          // 7 — нижняя граница git (опыт)
    mov     x9, #7
.Lus_floor_done:
    ldr     x10, [sp, #0]
    add     x10, x10, #1             // LCP + 1 — префикс уже однозначен
    cmp     x10, x9
    b.hs    .Lus_len_star
    mov     x10, x9
.Lus_len_star:
    str     x10, [x22]               // у разных объектов общий префикс < 40
    mov     x0, #1
    b       .Lus_ret
.Lus_none:
    mov     x0, #0
    str     xzr, [x22]
    b       .Lus_ret
.Lus_bad:
    mov     x0, #-1
    str     xzr, [x22]
.Lus_ret:
    add     sp, sp, #32
    ldp     x27, x28, [sp, #80]
    ldp     x25, x26, [sp, #64]
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #96
    ret
odb_shortest_unique_end:

// Совпадения префикса в индексе: x0 = 0 / 1 / 2 / -1 / -2.
// Кадр: [0] следующая строка, [8] первый SHA, [16] совпадений.
    .align 4
    .global odb_find_prefix
    .global odb_find_prefix_end

odb_find_prefix:
    stp     x29, x30, [sp, #-96]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    stp     x25, x26, [sp, #64]
    stp     x27, x28, [sp, #80]
    sub     sp, sp, #48
    ldr     x19, [x0]                // начало индекса
    mov     x20, x19
    ldr     x9, [x0, #8]
    add     x20, x20, x9             // конец данных
    ldr     x21, [x0, #16]           // префикс hex
    ldr     x22, [x0, #24]           // длина префикса
    ldr     x23, [x0, #32]           // буфер на 20 байт
    cmp     x22, #4
    b.lo    .Lufp_short              // префикс короче 4 hex
    mov     x9, #0
.Lufp_hex:
    cmp     x9, x22
    b.hs    .Lufp_hex_ok
    ldrb    w10, [x21, x9]
    orr     w10, w10, #0x20          // 'A'-'F' считаем как строчные
    sub     w10, w10, #0x30
    cmp     w10, #9
    b.ls    .Lufp_hex_next
    sub     w10, w10, #39            // 'a' - '0' - 10
    cmp     w10, #15
    b.hi    .Lufp_short              // в префиксе не hex
.Lufp_hex_next:
    add     x9, x9, #1
    b       .Lufp_hex
.Lufp_hex_ok:
    cmp     x22, #40
    b.hi    .Lufp_none               // префикс длиннее SHA не совпадает ни с чем
    str     xzr, [sp, #8]            // первый совпавший SHA
    str     xzr, [sp, #16]           // совпадений
    mov     x24, x19                 // начало текущей строки
.Lufp_line:
    cmp     x24, x20
    b.hs    .Lufp_scan_done
    mov     x0, x24
    mov     x1, x20
    bl      odb_idx_line_chk
    cbz     x0, .Lufp_bad            // неверная строка индекса
    str     x0, [sp, #0]
    mov     x9, #0
.Lufp_cmp:
    cmp     x9, x22
    b.hs    .Lufp_match
    ldrb    w10, [x24, x9]
    orr     w10, w10, #0x20
    ldrb    w11, [x21, x9]
    orr     w11, w11, #0x20
    cmp     w10, w11
    b.ne    .Lufp_next               // префикс другой
    add     x9, x9, #1
    b       .Lufp_cmp
.Lufp_match:
    ldr     x25, [sp, #8]            // первый совпавший SHA
    cbz     x25, .Lufp_first         // первое совпадение
    // второй и следующие: тот же объект или другой?
    mov     x9, #0
.Lufp_same:
    ldrb    w10, [x24, x9]
    orr     w10, w10, #0x20
    ldrb    w11, [x25, x9]
    orr     w11, w11, #0x20
    cmp     w10, w11
    b.ne    .Lufp_second             // другой объект — неоднозначно
    add     x9, x9, #1
    cmp     x9, #40
    b.lo    .Lufp_same
    b       .Lufp_next               // повтор того же SHA — всё ещё одно
.Lufp_first:
    str     x24, [sp, #8]
    mov     x10, #1
    str     x10, [sp, #16]
    b       .Lufp_next
.Lufp_second:
    mov     x10, #2
    str     x10, [sp, #16]           // два и больше
.Lufp_next:
    ldr     x24, [sp, #0]
    b       .Lufp_line
.Lufp_scan_done:
    ldr     x0, [sp, #16]
    cmp     x0, #1
    b.ne    .Lufp_ret                // 0 или 2
    ldr     x0, [sp, #8]
    mov     x1, x23
    bl      sha_hex_to_bin
    cbz     x0, .Lufp_bad            // hex строки не перевёлся (не должно быть)
    mov     x0, #1
    b       .Lufp_ret
.Lufp_none:
    mov     x0, #0
    b       .Lufp_ret
.Lufp_bad:
    mov     x0, #-1
    b       .Lufp_ret
.Lufp_short:
    mov     x0, #-2
.Lufp_ret:
    add     sp, sp, #48
    ldp     x27, x28, [sp, #80]
    ldp     x25, x26, [sp, #64]
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #96
    ret
odb_find_prefix_end:
// Весь интервал объектов с префиксом в ОТСОРТИРОВАННОМ наборе ключей.
// x0 = запрос {0: ключи (20 байт × N), 8: N, 16: префикс hex, 24: длина
// префикса 4..40, 32: буфер результата (20 байт × M), 40: M}.
// x0 = сколько объектов начинаются с префикса; -1 — неверные данные.
// Кадр: [0..19] префикс байтами, [24] полных байт, [32] нечётный ниббл,
// [40] lo, [48] hi, [56] совпадений, [64] буфер, [72] M,
// [80..99] предыдущий кандидат, [104] mid, [112] был ли предыдущий.
    .align 4
    .global odb_prefix_candidates
    .global odb_prefix_candidates_end

odb_prefix_candidates:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    stp     x23, x24, [sp, #-16]!
    stp     x25, x26, [sp, #-16]!
    sub     sp, sp, #128
    ldr     x19, [x0]                // ключи
    ldr     x20, [x0, #8]            // N
    ldr     x21, [x0, #16]           // префикс hex
    ldr     x22, [x0, #24]           // его длина
    cbz     x20, .Lopc_bad           // пустой набор
    cmp     x22, #4
    b.lo    .Lopc_bad                // короче 4 hex
    cmp     x22, #40
    b.hi    .Lopc_bad                // длиннее SHA
    ldr     x23, [x0, #32]           // буфер результата
    ldr     x24, [x0, #40]           // его вместимость
    mov     x9, #0
.Lopc_hex:
    lsr     x10, x9, #1              // байт префикса: номер hex / 2
    ldrb    w11, [x21, x9]
    orr     w11, w11, #0x20          // 'A'-'F' как строчные
    sub     w11, w11, #0x30
    cmp     w11, #9
    b.ls    .Lopc_nib
    sub     w11, w11, #39            // 'a' - '0' - 10
    cmp     w11, #15
    b.hi    .Lopc_bad                // не hex
.Lopc_nib:
    tbnz    x9, #0, .Lopc_low
    lsl     w11, w11, #4             // старший ниббл
    strb    w11, [sp, x10]
    b       .Lopc_hex_next
.Lopc_low:
    ldrb    w12, [sp, x10]
    orr     w12, w12, w11
    strb    w12, [sp, x10]
.Lopc_hex_next:
    add     x9, x9, #1
    cmp     x9, x22
    b.lo    .Lopc_hex
    lsr     x25, x22, #1             // полных байт
    str     x25, [sp, #24]
    and     x26, x22, #1
    str     x26, [sp, #32]           // нечётный ниббл
    // двоичный поиск нижней границы [lo, hi)
    str     xzr, [sp, #40]
    str     x20, [sp, #48]
.Lopc_bs:
    ldr     x9, [sp, #40]
    ldr     x10, [sp, #48]
    cmp     x9, x10
    b.hs    .Lopc_scan              // lo == hi — интервал найден
    add     x11, x9, x10
    lsr     x11, x11, #1             // mid
    str     x11, [sp, #104]
    mov     x12, #20
    mul     x12, x11, x12
    add     x12, x19, x12            // ключ mid
    mov     x13, #0
.Lopc_cmp:
    cmp     x13, x25
    b.hs    .Lopc_cmp_odd
    ldrb    w14, [x12, x13]
    ldrb    w15, [sp, x13]
    cmp     w14, w15
    b.lo    .Lopc_less
    b.hi    .Lopc_greater
    add     x13, x13, #1
    b       .Lopc_cmp
.Lopc_cmp_odd:
    ldr     x9, [sp, #32]
    cbz     x9, .Lopc_greater        // префикс покрыл ключ целиком — ключ больше
    ldrb    w14, [x12, x13]
    and     w14, w14, #0xF0          // ниббл ключа
    ldrb    w15, [sp, x13]
    cmp     w14, w15
    b.lo    .Lopc_less
    b       .Lopc_greater            // равенство нибблов: ключ не меньше префикса
.Lopc_greater:
    ldr     x9, [sp, #104]
    str     x9, [sp, #48]
    b       .Lopc_bs
.Lopc_less:
    ldr     x9, [sp, #104]
    add     x9, x9, #1
    str     x9, [sp, #40]
    b       .Lopc_bs
    // перебор интервала
.Lopc_scan:
    str     xzr, [sp, #56]           // совпадений
    str     xzr, [sp, #112]          // был ли предыдущий кандидат
.Lopc_scan_loop:
    ldr     x9, [sp, #40]
    cmp     x9, x20
    b.hs    .Lopc_done
    mov     x10, #20
    mul     x10, x9, x10
    add     x12, x19, x10            // ключ интервала
    mov     x13, #0
.Lopc_match:
    cmp     x13, x25
    b.hs    .Lopc_match_odd
    ldrb    w14, [x12, x13]
    ldrb    w15, [sp, x13]
    cmp     w14, w15
    b.ne    .Lopc_done               // префикс кончился
    add     x13, x13, #1
    b       .Lopc_match
.Lopc_match_odd:
    ldr     x9, [sp, #32]
    cbz     x9, .Lopc_hit
    ldrb    w14, [x12, x13]
    and     w14, w14, #0xF0
    ldrb    w15, [sp, x13]
    cmp     w14, w15
    b.ne    .Lopc_done
.Lopc_hit:
    // повтор того же ключа — тот же объект
    ldr     x9, [sp, #112]
    cbz     x9, .Lopc_new
    mov     x13, #0
.Lopc_same:
    ldrb    w14, [x12, x13]
    add     x15, sp, #80
    ldrb    w16, [x15, x13]
    cmp     w14, w16
    b.ne    .Lopc_new
    add     x13, x13, #1
    cmp     x13, #20
    b.lo    .Lopc_same
    b       .Lopc_next               // тот же объект — пропускаем
.Lopc_new:
    mov     x9, #1
    str     x9, [sp, #112]
    mov     x13, #0
.Lopc_keep:
    add     x15, sp, #80
    ldrb    w14, [x12, x13]
    strb    w14, [x15, x13]
    add     x13, x13, #1
    cmp     x13, #20
    b.lo    .Lopc_keep
    ldr     x9, [sp, #56]
    add     x9, x9, #1
    str     x9, [sp, #56]            // совпадений стало на одно больше
    sub     x9, x9, #1               // номер записи (с нуля)
    cmp     x9, x24
    b.hs    .Lopc_next               // буфер полон — считаем дальше, но не пишем
    mov     x10, #20
    mul     x10, x9, x10
    add     x10, x23, x10
    mov     x13, #0
.Lopc_store:
    ldrb    w14, [x12, x13]
    strb    w14, [x10, x13]
    add     x13, x13, #1
    cmp     x13, #20
    b.lo    .Lopc_store
.Lopc_next:
    ldr     x9, [sp, #40]
    add     x9, x9, #1
    str     x9, [sp, #40]
    b       .Lopc_scan_loop
.Lopc_done:
    ldr     x0, [sp, #56]
    b       .Lopc_ret
.Lopc_bad:
    mov     x0, #-1
.Lopc_ret:
    add     sp, sp, #128
    ldp     x25, x26, [sp], #16
    ldp     x23, x24, [sp], #16
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret
odb_prefix_candidates_end:

// Кратчайший однозначный префикс по отсортированному набору ключей.
// x0 = запрос {0: ключи, 8: N, 16: 40 hex, 24: адрес результата}.
// Кадр: [0..19] ключ запроса, [24] lo, [32] hi, [40] лучший LCP, [48] позиция.
    .align 4
    .global odb_shortest_prefix
    .global odb_shortest_prefix_end

odb_shortest_prefix:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    stp     x23, x24, [sp, #-16]!
    sub     sp, sp, #64
    ldr     x19, [x0]                // ключи
    ldr     x20, [x0, #8]            // N
    ldr     x21, [x0, #16]           // 40 hex
    ldr     x22, [x0, #24]           // адрес результата
    str     xzr, [x22]
    cbz     x20, .Lusp_bad           // пустой набор
    mov     x9, #0                   // номер байта
.Lusp_byte:
    lsl     x10, x9, #1              // позиция первого hex байта
    ldrb    w11, [x21, x10]
    orr     w11, w11, #0x20          // 'A'-'F' считаем строчными
    sub     w11, w11, #0x30
    cmp     w11, #9
    b.ls    .Lusp_hi
    sub     w11, w11, #39            // 'a' - '0' - 10
    cmp     w11, #15
    b.hi    .Lusp_bad                // не hex
.Lusp_hi:
    lsl     w12, w11, #4
    add     x13, x10, #1
    ldrb    w11, [x21, x13]
    orr     w11, w11, #0x20
    sub     w11, w11, #0x30
    cmp     w11, #9
    b.ls    .Lusp_lo
    sub     w11, w11, #39
    cmp     w11, #15
    b.hi    .Lusp_bad
.Lusp_lo:
    orr     w12, w12, w11
    strb    w12, [sp, x9]
    add     x9, x9, #1
    cmp     x9, #20
    b.lo    .Lusp_byte
    // двоичный поиск в [lo, hi)
    str     xzr, [sp, #24]
    str     x20, [sp, #32]
.Lusp_bs:
    ldr     x9, [sp, #24]
    ldr     x10, [sp, #32]
    cmp     x9, x10
    b.hs    .Lusp_none               // объекта нет
    add     x11, x9, x10
    lsr     x11, x11, #1             // mid
    str     x11, [sp, #48]
    mov     x12, #20
    mul     x12, x11, x12
    add     x12, x19, x12            // ключ mid
    mov     x13, #0
.Lusp_cmp:
    ldrb    w14, [x12, x13]
    ldrb    w15, [sp, x13]
    cmp     w14, w15
    b.lo    .Lusp_less               // ключ меньше запроса
    b.hi    .Lusp_greater            // ключ больше запроса
    add     x13, x13, #1
    cmp     x13, #20
    b.lo    .Lusp_cmp
    b       .Lusp_found              // точное совпадение
.Lusp_less:
    ldr     x9, [sp, #48]
    add     x9, x9, #1
    str     x9, [sp, #24]
    b       .Lusp_bs
.Lusp_greater:
    ldr     x9, [sp, #48]
    str     x9, [sp, #32]
    b       .Lusp_bs
.Lusp_found:
    str     xzr, [sp, #40]
    ldr     x9, [sp, #48]
    cbz     x9, .Lusp_right
    sub     x9, x9, #1
    mov     x10, #20
    mul     x10, x9, x10             // левый сосед
    add     x0, x19, x10
    mov     x1, sp
    bl      .Lusp_lcp
    str     x0, [sp, #40]
.Lusp_right:
    ldr     x9, [sp, #48]
    add     x9, x9, #1
    cmp     x9, x20
    b.hs    .Lusp_len
    mov     x10, #20
    mul     x10, x9, x10             // правый сосед
    add     x0, x19, x10
    mov     x1, sp
    bl      .Lusp_lcp
    ldr     x11, [sp, #40]
    cmp     x0, x11
    b.ls    .Lusp_len
    str     x0, [sp, #40]
.Lusp_len:
    clz     x9, x20                  // msb(числа объектов)
    mov     x10, #63
    sub     x9, x10, x9
    add     x9, x9, #4
    lsr     x9, x9, #2               // (msb + 1 + 3) / 4 — стартовая длина git
    cmp     x9, #7
    b.hs    .Lusp_floor
    mov     x9, #7                   // нижняя граница git
.Lusp_floor:
    ldr     x10, [sp, #40]
    add     x10, x10, #1             // LCP + 1 — префикс уже однозначен
    cmp     x10, x9
    b.hs    .Lusp_cap
    mov     x10, x9
.Lusp_cap:
    cmp     x10, #40
    b.ls    .Lusp_store
    mov     x10, #40
.Lusp_store:
    str     x10, [x22]
    mov     x0, #1
    b       .Lusp_ret
.Lusp_none:
    mov     x0, #0
    b       .Lusp_ret
.Lusp_bad:
    mov     x0, #-1
    str     xzr, [x22]
.Lusp_ret:
    add     sp, sp, #64
    ldp     x23, x24, [sp], #16
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret

// Общий префикс ключа x0 с ключом запроса x1 в hex-символах; x0 — длина.
.Lusp_lcp:
    mov     x9, #0
.Lusp_lcp_byte:
    ldrb    w10, [x0, x9]
    ldrb    w11, [x1, x9]
    cmp     w10, w11
    b.ne    .Lusp_lcp_diff
    add     x9, x9, #1
    cmp     x9, #20
    b.lo    .Lusp_lcp_byte
    mov     x0, #40                  // совпали полностью
    ret
.Lusp_lcp_diff:
    lsl     x10, x9, #1              // 2 * совпавших байт
    ldrb    w11, [x1, x9]
    lsr     w11, w11, #4             // старший ниббл запроса
    ldrb    w12, [x0, x9]
    lsr     w12, w12, #4             // старший ниббл ключа
    cmp     w11, w12
    b.ne    .Lusp_lcp_ret            // старшие нибблы разные — префикс кончился
    add     x10, x10, #1             // старшие нибблы совпали: ещё один hex
.Lusp_lcp_ret:
    mov     x0, x10
    ret
odb_shortest_prefix_end:

// Разыменование цепочки annotated tag: x0 = 1 / 0 / -1 / -2 / -3 / -4.
// Кадр: [0..39] 40 hex текущего объекта, [48..87] запрос odb_idx_hash_find,
// [88..111] запрос tag_target, [112] смещение тела, [120] размер тела.
    .align 4
    .global odb_resolve_deref
    .global odb_resolve_deref_end

odb_resolve_deref:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    stp     x23, x24, [sp, #-16]!
    stp     x25, x26, [sp, #-16]!
    stp     x27, x28, [sp, #-16]!
    sub     sp, sp, #144
    mov     x19, x0                  // запрос
    ldr     x20, [x19, #32]          // 40 hex текущего объекта
    mov     x21, #0                  // разыменований тега сделано
    ldr     x22, [x19, #72]          // буфер тела тега
    ldr     x23, [x19, #80]          // его вместимость
.Lodr_step:
    ldr     x9, [x19]
    str     x9, [sp, #48]
    ldr     x9, [x19, #8]
    str     x9, [sp, #56]
    ldr     x9, [x19, #16]
    str     x9, [sp, #64]
    ldr     x9, [x19, #24]
    str     x9, [sp, #72]
    str     x20, [sp, #80]
    add     x0, sp, #48
    bl      odb_idx_hash_find
    cmp     x0, #-1
    b.eq    .Lodr_bad                // неверная строка индекса
    cbz     x0, .Lodr_none           // объекта нет
    mov     x24, x1                  // тип объекта
    str     x2, [sp, #112]           // смещение в objects.bin
    str     x3, [sp, #120]           // размер тела
    cmp     x24, #4
    b.eq    .Lodr_tag
    mov     x0, x20
    ldr     x1, [x19, #40]
    bl      sha_hex_to_bin
    cbz     x0, .Lodr_bad
    mov     x0, #1
    mov     x1, x24
    b       .Lodr_ret
.Lodr_tag:
    ldr     x9, [x19, #48]
    cmp     x21, x9
    b.hs    .Lodr_limit             // предел шагов исчерпан
    ldr     x9, [sp, #120]
    cmp     x9, x23
    b.hi    .Lodr_short             // тело тега не влезло в переданный буфер
    ldr     x0, [x19, #64]           // контекст callback'а
    ldr     x1, [sp, #112]           // смещение тела
    mov     x2, x22                  // буфер тела
    mov     x3, x9                   // длина
    ldr     x9, [x19, #56]           // чтение тела
    blr     x9
    tbnz    x0, #63, .Lodr_refuse    // отказ callback'а
    ldr     x9, [sp, #120]
    cmp     x0, x9
    b.ne    .Lodr_refuse             // дочитано не столько, сколько просили
    str     x22, [sp, #88]           // запрос tag_target
    str     x9, [sp, #96]
    ldr     x9, [x19, #40]
    str     x9, [sp, #104]
    add     x0, sp, #88
    bl      tag_target
    cbz     x0, .Lodr_bad            // тело тега не разбирается
    ldr     x0, [x19, #40]
    mov     x1, sp
    bl      sha_bin_to_hex           // цель тега — 40 hex для следующего шага
    mov     x20, sp
    add     x21, x21, #1
    b       .Lodr_step
.Lodr_none:
    mov     x0, #0
    b       .Lodr_ret
.Lodr_limit:
    mov     x0, #-2
    b       .Lodr_ret
.Lodr_short:
    mov     x0, #-4                  // «не влезло» — отдельный код
    b       .Lodr_ret
.Lodr_bad:
    mov     x0, #-1
    b       .Lodr_ret
.Lodr_refuse:
    mov     x0, #-3
.Lodr_ret:
    add     sp, sp, #144
    ldp     x27, x28, [sp], #16
    ldp     x25, x26, [sp], #16
    ldp     x23, x24, [sp], #16
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret
odb_resolve_deref_end:

    .section .rodata
    .align 4

// 1 — hex-символ, 0 — не hex (нужна проверке строки индекса: без неё
// пришлось бы звать odb_idx_parse_line на каждой строке).
odb_hex_tab:
    .zero 48                         // 0x00-0x2F
    .fill 10, 1, 1                   // '0'-'9'
    .zero 7                          // 0x3A-0x40
    .fill 6, 1, 1                    // 'A'-'F'
    .zero 26                         // 0x47-0x60
    .fill 6, 1, 1                    // 'a'-'f'
    .zero 153                        // 0x67-0xFF

// Ключевые слова tag_target: без NUL — длина задаётся явно.
odb_tagk_object:    .ascii "object"
odb_tagk_type:      .ascii "type"

// Константы раскладки .idx v2 для make check-tables: в x86-64 ядре они
// зашиты в код (%define GITIDX_*), здесь выписаны таблицей.
//   шапка 1032 (8 + 256*4), трейлер 40, имена с 1032, запись 28 (20+4+4).
    .align 4
    .global odb_consts
odb_consts:
    .word 1032, 40, 1032, 28

    .section .note.GNU-stack,"",@progbits
