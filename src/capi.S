// Обёртки ядра со структурным выходом для C: результат функции, возвращаемый
// в нескольких регистрах, раскладывается в структуру вызывающего. Из C такие
// функции напрямую не вызвать (C видит только x0), поэтому C-API ядра —
// это обёртки здесь, без ассемблерных мостов в C.
//
// Порт x86-64 ядра (src/capi.asm основного проекта), символы 1:1, коды
// возврата и раскладка структур — те же. Слой работает только с буферами
// вызывающего: системных вызовов, файлов и состояния в .bss нет. Обёртки
// ничего не считают — вызывают функцию ядра и перекладывают регистры в поля
// по 8 байт.
//
// Соглашение вызова — AAPCS64, как у остального порта: запрос — указатель в
// x0 (у x86-64 это RDI), результат обёртки — x0. Выходные значения функций
// ядра идут по порядку x0, x1, x2, x3, x4 — ровно как RAX, RDX, RCX, R8, R9 в
// контракте x86-64, поэтому поле i структуры результата заполняется из
// регистра x_i. Драйвер (minigit/kernel.h) объявляет обёртки как
// `long имя(const запрос *)`, то есть собирается под aarch64 без правок.
//
// Контракты (docs/CONTRACT.md основного проекта, срезы 9, 11, 21, 23a, 24a,
// 25а; регистры x86-64 -> поля структур те же, что в src/capi.asm):
//   odb_idx_find_s: x0 = запрос {0: objects.idx, 8: длина, 16: 40 hex,
//               24: адрес результата}. Результат — 4 поля по 8 байт:
//               {0: найдено (1 / 0 / -1 — неверная строка), 8: тип,
//               16: смещение, 24: размер}. Возврат обёртки — код поиска.
//   tree_next_entry_s: x0 = запрос {0: тело дерева, 8: длина,
//               16: адрес курсора (u64, вход и выход), 24: адрес результата}.
//               Результат — 4 поля: {0: имя (указатель), 8: длина имени,
//               16: режим, 24: 20 байт SHA (указатель)}. Возврат 1 / 0 / -1;
//               курсор следующего вызова пишется по адресу 16 запроса.
//   odb_idx_hash_find_s: x0 = запрос {0: idx, 8: длина idx, 16: таблица,
//               24: число бит n, 32: 40 hex, 40: адрес результата}. Поля и
//               коды — как у odb_idx_find_s.
//   ref_parse_loose_s: x0 = запрос {0: содержимое, 8: длина, 16: буфер 20,
//               24: адрес результата}. Результат — 3 поля {вид, указатель на
//               цель, длина цели}. Возврат — вид (0/1/2). Для видов 1 и 0
//               поля 8 и 16 нулевые.
//   refs_next_packed_s: x0 = запрос {0: packed-refs, 8: длина, 16: адрес
//               курсора (вход и выход), 24: адрес результата}. Результат —
//               3 поля {40 hex, имя, длина имени}. Возврат 1 / 0.
//   commit_next_parent_s: x0 = запрос {0: тело, 8: длина, 16: адрес курсора,
//               24: адрес результата}. Результат — 1 поле {указатель на
//               40 hex родителя}. Возврат 1 / 0.
//   tag_field_s: x0 = запрос {0: тело, 8: длина, 16: ключевое слово, 24: его
//               длина, 32: адрес результата}. Результат — 2 поля {значение,
//               длина значения}. Возврат 1 / 0.
//   ref_short_name_s: x0 = запрос {0: имя, 8: длина, 16: адрес результата}.
//               Результат — 2 поля {указатель на последний компонент, длина}.
//               Возврат 1 / 0.
//   tag_target_s: x0 = запрос {0: тело tag, 8: длина, 16: буфер 20,
//               24: адрес результата}. В результат кладётся тип цели (x1
//               ядра); возврат — x0 ядра (1 / 0).
//   odb_resolve_deref_s: x0 = запрос {0..80 — как у odb_resolve_deref,
//               88: адрес результата}. В результат кладётся тип итогового
//               объекта (x1 ядра); возврат — x0 ядра.
//   inflate_lim_s: x0 = запрос {0: поток, 8: длина, 16: буфер вывода,
//               24: вместимость, 32: адрес результата}. Результат — 3 поля
//               {код (байты, -1, -2), адрес первого байта за потоком, inf_err
//               dword со знаком}. Возврат 0 — передано; -1 — битый запрос
//               (нулевой адрес потока, буфера вывода или результата).
//   obj_parse_header_s: x0 = запрос {0: данные, 8: длина, 16: адрес
//               результата}. Результат — 2 поля {тип 1..4 (0 — битый), смещение
//               тела}. Возврат 0 — передано; -1 — битый запрос.
//   odb_gitidx_find_s: x0 = запрос {0: idx, 8: длина idx, 16: 20 байт ключа,
//               24: адрес результата}. Результат — 3 поля {найдено (1/0/-1),
//               смещение в .pack, 1 — из таблицы больших смещений}. Возврат
//               0 — передано; -1 — битый запрос.
//   pack_read_header_s: x0 = запрос {0: пак, 8: длина, 16: адрес результата}.
//               Результат — 3 поля {1/0, версия, число объектов}.
//   pack_next_header_s: x0 = запрос {0: пак, 8: конец данных, 16: курсор,
//               24: адрес результата}. Результат — 4 поля {1/0, тип записи,
//               размер из заголовка, курсор за заголовком}.
//   pack_read_ofs_s: x0 = запрос {0: пак, 8: конец данных, 16: курсор,
//               24: адрес результата}. Результат — 3 поля {1/0, расстояние до
//               базы, курсор за числом}.
//   pack_read_ref_delta_s: x0 = запрос {0: пак, 8: конец данных, 16: курсор,
//               24: адрес результата}. Результат — 3 поля {1/0, указатель на
//               20 байт SHA базы, курсор за ними}.
//   pack_inflate_entry_s: x0 = запрос {0: пак, 8: граница записи, 16: курсор,
//               24: буфер, 32: вместимость, 40: адрес результата}. Результат —
//               3 поля {код (байты, -1, -2, -3), адрес за потоком, inf_err со
//               знаком}. Возврат 0 — передано; -1 — битый запрос.
//   odb_gitidx_prefix_range_s: x0 = запрос {0: idx, 8: длина idx, 16: префикс
//               hex, 24: длина префикса, 32: адрес результата}. Результат —
//               4 поля {найдено (1/0/-1), номер первого, номер за последним,
//               число совпадений}. Возврат 0 — передано; -1 — битый запрос.
//   inflate_head_s: x0 = запрос {0: поток, 8: длина, 16: буфер вывода,
//               24: сколько байт вывода нужно, 32: адрес результата}.
//               Результат — 4 поля {код, адрес за потоком, сколько байт
//               ДОПИСАНО, inf_err со знаком}. Дописано = inf_out минус начало
//               буфера. Возврат 0 — передано; -1 — битый запрос.
//   delta_varint_s: x0 = запрос {0: данные, 8: длина, 16: курсор (смещение),
//               24: адрес результата}. Результат — 3 поля {1 — разобрано /
//               0 — нет, значение, курсор за числом}. Возврат 0 — передано;
//               -1 — битый запрос.
//
// Callee-saved (x19-x28, fp, lr) на границе обёрток сохраняются, в том числе
// вокруг вызовов ядра: указатель запроса и адрес результата живут в x19/x20.
// Кадр — парами stp/ldp, поэтому sp всегда выровнен на 16. Байты за пределами
// переданных буферов не читаются. Little-endian (AArch64 LE).

    .text
    .align 4

// odb_idx_find в структуру: возврат 1 / 0 / -1, поля — по адресу 24 запроса.
    .global odb_idx_find_s
    .global odb_idx_find_s_end

odb_idx_find_s:
    stp     x19, x30, [sp, #-16]!
    ldr     x19, [x0, #24]           // адрес результата
    ldr     x2, [x0, #16]            // 40 hex
    ldr     x1, [x0, #8]             // длина индекса
    ldr     x10, [x0]                // objects.idx
    mov     x0, x10
    bl      odb_idx_find
    str     x0, [x19]                // найдено
    stp     x1, x2, [x19, #8]        // тип, смещение
    str     x3, [x19, #24]           // размер
    ldp     x19, x30, [sp], #16
    ret
odb_idx_find_s_end:

// tree_next_entry в структуру и курсор: возврат 1 / 0 / -1.
    .align 4
    .global tree_next_entry_s
    .global tree_next_entry_s_end

tree_next_entry_s:
    stp     x19, x20, [sp, #-16]!
    stp     x21, x30, [sp, #-16]!
    ldr     x20, [x0, #16]           // адрес курсора (вход и выход)
    ldr     x19, [x0, #24]           // адрес результата
    ldr     x21, [x0]                // тело дерева
    ldr     x2, [x20]                // курсор прошлого вызова (0 — первый)
    ldr     x1, [x0, #8]             // длина тела
    mov     x0, x21
    bl      tree_next_entry
    str     x4, [x20]                // курсор следующего вызова
    str     x0, [x19]                // имя (0 — конец, -1 — не дерево)
    stp     x1, x2, [x19, #8]        // длина имени, режим
    str     x3, [x19, #24]           // 20 байт SHA
    cmn     x0, #1
    b.eq    .Ltnes_bad
    cbz     x0, .Ltnes_none
    mov     x0, #1                   // запись дерева
    b       .Ltnes_ret
.Ltnes_none:
    mov     x0, #0                   // записей не осталось
    b       .Ltnes_ret
.Ltnes_bad:
    mov     x0, #-1                  // тело не дерево
.Ltnes_ret:
    ldp     x21, x30, [sp], #16
    ldp     x19, x20, [sp], #16
    ret
tree_next_entry_s_end:

// odb_idx_hash_find в структуру: возврат 1 / 0 / -1, поля — по адресу 40.
    .align 4
    .global odb_idx_hash_find_s
    .global odb_idx_hash_find_s_end

odb_idx_hash_find_s:
    stp     x19, x30, [sp, #-16]!
    ldr     x19, [x0, #40]           // адрес результата
    bl      odb_idx_hash_find        // запрос тот же: поля 0..32 совпадают
    str     x0, [x19]                // найдено
    stp     x1, x2, [x19, #8]        // тип, смещение
    str     x3, [x19, #24]           // размер
    ldp     x19, x30, [sp], #16
    ret
odb_idx_hash_find_s_end:

// ref_parse_loose в структуру: возврат — вид, поля — по адресу 24 запроса.
// Регистры ядра: x1 = цель символической ссылки, x2 = её длина.
    .align 4
    .global ref_parse_loose_s
    .global ref_parse_loose_s_end

ref_parse_loose_s:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0                  // запрос: после вызова берём из него адрес
    ldr     x1, [x19, #8]            // длина содержимого
    ldr     x0, [x19]                // содержимое файла ссылки
    ldr     x2, [x19, #16]           // буфер на 20 байт
    bl      ref_parse_loose
    ldr     x10, [x19, #24]          // адрес результата
    str     x0, [x10]                // вид
    cmp     x0, #2
    b.ne    .Lrpls_none              // вид 1 и 0: цели-имени нет
    stp     x1, x2, [x10, #8]        // указатель на цель, длина цели
    b       .Lrpls_ret
.Lrpls_none:
    stp     xzr, xzr, [x10, #8]
.Lrpls_ret:
    ldp     x19, x30, [sp], #16
    ret
ref_parse_loose_s_end:

// refs_next_packed в структуру и курсор: возврат 1 / 0.
    .align 4
    .global refs_next_packed_s
    .global refs_next_packed_s_end

refs_next_packed_s:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0                  // запрос
    ldr     x9, [x19, #16]           // адрес курсора (вход и выход)
    ldr     x2, [x9]                 // курсор прошлого вызова (0 — первый)
    ldr     x1, [x19, #8]            // длина packed-refs
    ldr     x0, [x19]                // содержимое packed-refs
    bl      refs_next_packed
    ldr     x9, [x19, #16]
    str     x3, [x9]                 // курсор следующего вызова
    ldr     x9, [x19, #24]           // адрес результата
    str     x0, [x9]                 // 40 hex записи
    cbz     x0, .Lrnps_none
    stp     x1, x2, [x9, #8]         // имя, длина имени
    mov     x0, #1                   // запись
    b       .Lrnps_ret
.Lrnps_none:
    stp     xzr, xzr, [x9, #8]
    mov     x0, #0                   // записей не осталось
.Lrnps_ret:
    ldp     x19, x30, [sp], #16
    ret
refs_next_packed_s_end:

// commit_next_parent в структуру и курсор: возврат 1 / 0.
    .align 4
    .global commit_next_parent_s
    .global commit_next_parent_s_end

commit_next_parent_s:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0                  // запрос
    ldr     x9, [x19, #16]           // адрес курсора (вход и выход)
    ldr     x2, [x9]                 // курсор прошлого вызова (0 — первый)
    ldr     x1, [x19, #8]            // длина тела
    ldr     x0, [x19]                // тело коммита
    bl      commit_next_parent
    ldr     x9, [x19, #16]
    str     x1, [x9]                 // курсор следующего вызова
    ldr     x9, [x19, #24]           // адрес результата
    str     x0, [x9]                 // 40 hex родителя
    cbz     x0, .Lcnps_none
    mov     x0, #1                   // родитель есть
    b       .Lcnps_ret
.Lcnps_none:
    mov     x0, #0                   // родителей не осталось
.Lcnps_ret:
    ldp     x19, x30, [sp], #16
    ret
commit_next_parent_s_end:

// tag_field в структуру: возврат 1 / 0, значение — по адресу 32 запроса.
    .align 4
    .global tag_field_s
    .global tag_field_s_end

tag_field_s:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0                  // запрос
    ldr     x2, [x19, #16]           // ключевое слово
    ldr     x3, [x19, #24]           // его длина
    ldr     x1, [x19, #8]            // длина тела
    ldr     x0, [x19]                // тело
    bl      tag_field
    ldr     x9, [x19, #32]           // адрес результата
    str     x0, [x9]                 // значение
    str     x1, [x9, #8]             // длина значения
    cbz     x0, .Ltfs_none
    mov     x0, #1                   // поле есть
    b       .Ltfs_ret
.Ltfs_none:
    mov     x0, #0                   // поля нет
.Ltfs_ret:
    ldp     x19, x30, [sp], #16
    ret
tag_field_s_end:

// ref_short_name в структуру: возврат 1 / 0.
    .align 4
    .global ref_short_name_s
    .global ref_short_name_s_end

ref_short_name_s:
    stp     x19, x30, [sp, #-16]!
    mov     x19, x0                  // запрос
    ldr     x1, [x19, #8]            // длина имени
    ldr     x0, [x19]                // полное имя
    bl      ref_short_name
    ldr     x9, [x19, #16]           // адрес результата
    str     x0, [x9]                 // указатель на последний компонент
    str     x1, [x9, #8]             // его длина
    cbz     x0, .Lrsns_none
    mov     x0, #1                   // имя верно
    b       .Lrsns_ret
.Lrsns_none:
    mov     x0, #0                   // имени нет
.Lrsns_ret:
    ldp     x19, x30, [sp], #16
    ret
ref_short_name_s_end:

// tag_target в структуру (срез 14): тип цели — x1 ядра — кладётся по адресу из
// поля 24 запроса. Буфер 20 байт по полю 16 заполняет сама tag_target.
    .align 4
    .global tag_target_s
    .global tag_target_s_end

tag_target_s:
    stp     x19, x30, [sp, #-16]!
    ldr     x19, [x0, #24]           // адрес результата (тип цели)
    bl      tag_target
    str     x1, [x19]                // тип 1..4 (при отказе — мусор, x0 = 0)
    ldp     x19, x30, [sp], #16
    ret
tag_target_s_end:

// odb_resolve_deref в структуру (срез 14): тип итогового объекта — x1 ядра —
// кладётся по адресу из поля 88 запроса (поля 0..80 — как у самой функции).
    .align 4
    .global odb_resolve_deref_s
    .global odb_resolve_deref_s_end

odb_resolve_deref_s:
    stp     x19, x30, [sp, #-16]!
    ldr     x19, [x0, #88]           // адрес результата (тип объекта)
    bl      odb_resolve_deref
    str     x1, [x19]
    ldp     x19, x30, [sp], #16
    ret
odb_resolve_deref_s_end:

// inflate_lim в структуру (срез 21): код, конец потока (x9) и inf_err.
// Поля 0..24 запроса — как у inflate_lim, поле 32 — адрес результата.
// Битый запрос (нулевой адрес потока, вывода или результата) — возврат -1,
// структура не пишется. inf_err читается dword и расширяется со знаком в
// 8 байт; коды 0..9 положительны, но расширение в контракте.
    .align 4
    .global inflate_lim_s
    .global inflate_lim_s_end

inflate_lim_s:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0                  // запрос
    ldr     x20, [x19, #32]          // адрес результата
    ldr     x9, [x19]                // сжатый поток
    cbz     x9, .Lilms_bad
    ldr     x10, [x19, #16]          // буфер вывода
    cbz     x10, .Lilms_bad
    cbz     x20, .Lilms_bad
    ldr     x1, [x19, #8]            // длина потока
    mov     x2, x10                  // буфер вывода
    ldr     w3, [x19, #24]           // вместимость буфера вывода
    mov     x0, x9                   // сжатый поток
    bl      inflate_lim
    str     x0, [x20]                // число байт, -1, -2
    str     x9, [x20, #8]            // первый байт за zlib-потоком
    adrp    x10, inf_err
    add     x10, x10, :lo12:inf_err
    ldrsw   x11, [x10]
    str     x11, [x20, #16]          // код ошибки со знаком
    mov     x0, #0                   // передано
    b       .Lilms_ret
.Lilms_bad:
    mov     x0, #-1                  // битый запрос
.Lilms_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret
inflate_lim_s_end:

// obj_parse_header в структуру (срез 21): тип (x0) и смещение тела (x1)
// кладутся по адресу из поля 16 запроса. Битый заголовок — тип 0 и
// смещение 0: возврат 0 значит «передано», а не «верный заголовок».
    .align 4
    .global obj_parse_header_s
    .global obj_parse_header_s_end

obj_parse_header_s:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0                  // запрос
    ldr     x20, [x19, #16]          // адрес результата
    ldr     x9, [x19]                // данные объекта
    cbz     x9, .Lophs_bad
    cbz     x20, .Lophs_bad
    ldr     x1, [x19, #8]            // длина
    mov     x0, x9
    bl      obj_parse_header
    str     x0, [x20]                // тип 1..4 (0 — битый заголовок)
    str     x1, [x20, #8]            // смещение тела после "\0"
    mov     x0, #0                   // передано
    b       .Lophs_ret
.Lophs_bad:
    mov     x0, #-1                  // битый запрос
.Lophs_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret
obj_parse_header_s_end:

// odb_gitidx_find в структуру (срез 23a): возврат 0 — передано, -1 — битый
// запрос. Три поля результата заполняются всегда, когда запрос цел, даже при
// x0 ядра 0 и -1 (это ответ поиска).
    .align 4
    .global odb_gitidx_find_s
    .global odb_gitidx_find_s_end

odb_gitidx_find_s:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0                  // запрос
    ldr     x20, [x19, #24]          // адрес результата
    ldr     x9, [x19]                // .idx пака
    cbz     x9, .Logifs_bad
    cbz     x20, .Logifs_bad
    ldr     x2, [x19, #16]           // 20 байт ключа
    cbz     x2, .Logifs_bad
    ldr     x1, [x19, #8]            // длина idx
    mov     x0, x9
    bl      odb_gitidx_find
    str     x0, [x20]                // найдено: 1 / 0 / -1
    str     x1, [x20, #8]            // смещение в .pack
    str     x2, [x20, #16]           // 1 — из таблицы больших смещений
    mov     x0, #0                   // передано
    b       .Logifs_ret
.Logifs_bad:
    mov     x0, #-1                  // битый запрос
.Logifs_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret
odb_gitidx_find_s_end:

// pack_read_header в структуру (срез 23a): возврат 0 — передано, -1 — битый
// запрос (нулевой адрес пака или результата).
    .align 4
    .global pack_read_header_s
    .global pack_read_header_s_end

pack_read_header_s:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0                  // запрос
    ldr     x20, [x19, #16]          // адрес результата
    ldr     x9, [x19]                // пак
    cbz     x9, .Lprhs_bad
    cbz     x20, .Lprhs_bad
    ldr     x1, [x19, #8]            // длина пака
    mov     x0, x9
    bl      pack_read_header
    str     x0, [x20]                // 1 — заголовок верен, 0 — нет
    stp     x1, x2, [x20, #8]        // версия, число объектов
    mov     x0, #0                   // передано
    b       .Lprhs_ret
.Lprhs_bad:
    mov     x0, #-1                  // битый запрос
.Lprhs_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret
pack_read_header_s_end:

// pack_next_header в структуру (срез 23a): возврат 0 — передано, -1 — битый
// запрос. Курсор за заголовком — в поле 24 структуры.
    .align 4
    .global pack_next_header_s
    .global pack_next_header_s_end

pack_next_header_s:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0                  // запрос
    ldr     x20, [x19, #24]          // адрес результата
    ldr     x9, [x19]                // пак
    cbz     x9, .Lpnhs_bad
    cbz     x20, .Lpnhs_bad
    ldr     x2, [x19, #16]           // курсор заголовка записи
    ldr     x1, [x19, #8]            // конец данных
    mov     x0, x9
    bl      pack_next_header
    str     x0, [x20]                // 1 — заголовок разобран, 0 — нет
    stp     x1, x2, [x20, #8]        // тип записи, размер из заголовка
    str     x3, [x20, #24]           // курсор за заголовком
    mov     x0, #0                   // передано
    b       .Lpnhs_ret
.Lpnhs_bad:
    mov     x0, #-1                  // битый запрос
.Lpnhs_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret
pack_next_header_s_end:

// pack_read_ofs в структуру (срез 23a): возврат 0 — передано, -1 — битый
// запрос. Расстояние до базы — в поле 8, курсор за числом — в поле 16.
    .align 4
    .global pack_read_ofs_s
    .global pack_read_ofs_s_end

pack_read_ofs_s:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0                  // запрос
    ldr     x20, [x19, #24]          // адрес результата
    ldr     x9, [x19]                // пак
    cbz     x9, .Lpros_bad
    cbz     x20, .Lpros_bad
    ldr     x2, [x19, #16]           // курсор первого байта расстояния
    ldr     x1, [x19, #8]            // конец данных
    mov     x0, x9
    bl      pack_read_ofs
    str     x0, [x20]                // 1 — число разобрано, 0 — нет
    stp     x1, x2, [x20, #8]        // расстояние до базы, курсор за числом
    mov     x0, #0                   // передано
    b       .Lpros_ret
.Lpros_bad:
    mov     x0, #-1                  // битый запрос
.Lpros_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret
pack_read_ofs_s_end:

// pack_read_ref_delta в структуру (срез 23a): возврат 0 — передано, -1 — битый
// запрос. Указатель на 20 байт SHA базы — в поле 8, курсор — в поле 16.
    .align 4
    .global pack_read_ref_delta_s
    .global pack_read_ref_delta_s_end

pack_read_ref_delta_s:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0                  // запрос
    ldr     x20, [x19, #24]          // адрес результата
    ldr     x9, [x19]                // пак
    cbz     x9, .Lprds_bad
    cbz     x20, .Lprds_bad
    ldr     x2, [x19, #16]           // курсор первого байта SHA базы
    ldr     x1, [x19, #8]            // конец данных
    mov     x0, x9
    bl      pack_read_ref_delta
    str     x0, [x20]                // 1 — SHA есть, 0 — обрезано
    stp     x1, x2, [x20, #8]        // 20 байт SHA базы, курсор за ними
    mov     x0, #0                   // передано
    b       .Lprds_ret
.Lprds_bad:
    mov     x0, #-1                  // битый запрос
.Lprds_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret
pack_read_ref_delta_s_end:

// pack_inflate_entry в структуру (срез 23a): возврат 0 — передано, -1 — битый
// запрос (нулевой адрес пака, буфера вывода или результата). Код ошибки
// inf_err читается dword и расширяется со знаком — как у inflate_lim_s.
    .align 4
    .global pack_inflate_entry_s
    .global pack_inflate_entry_s_end

pack_inflate_entry_s:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0                  // запрос
    ldr     x9, [x19]                // пак
    cbz     x9, .Lpies_bad
    ldr     x10, [x19, #24]          // буфер вывода
    cbz     x10, .Lpies_bad
    ldr     x20, [x19, #40]          // адрес результата
    cbz     x20, .Lpies_bad
    ldr     x1, [x19, #8]            // граница записи
    ldr     x2, [x19, #16]           // курсор сжатого потока
    mov     x3, x10                  // буфер вывода
    ldr     x4, [x19, #32]           // вместимость буфера
    mov     x0, x9
    bl      pack_inflate_entry
    str     x0, [x20]                // число байт, -1, -2, -3
    str     x1, [x20, #8]            // первый байт за zlib-потоком
    adrp    x10, inf_err
    add     x10, x10, :lo12:inf_err
    ldrsw   x11, [x10]
    str     x11, [x20, #16]          // код ошибки со знаком
    mov     x0, #0                   // передано
    b       .Lpies_ret
.Lpies_bad:
    mov     x0, #-1                  // битый запрос
.Lpies_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret
pack_inflate_entry_s_end:

// odb_gitidx_prefix_range в структуру (срез 24a): возврат 0 — передано, -1 —
// битый запрос (нулевые idx, префикс или адрес результата). Четыре поля
// результата заполняются всегда, когда запрос цел, даже при x0 ядра 0 и -1
// (это ответ поиска) — как у odb_gitidx_find_s.
    .align 4
    .global odb_gitidx_prefix_range_s
    .global odb_gitidx_prefix_range_s_end

odb_gitidx_prefix_range_s:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0                  // запрос
    ldr     x20, [x19, #32]          // адрес результата
    ldr     x9, [x19]                // .idx пака
    cbz     x9, .Logiprs_bad
    cbz     x20, .Logiprs_bad
    ldr     x2, [x19, #16]           // префикс в hex
    cbz     x2, .Logiprs_bad
    ldr     x1, [x19, #8]            // длина idx
    ldr     x3, [x19, #24]           // длина префикса
    mov     x0, x9
    bl      odb_gitidx_prefix_range
    str     x0, [x20]                // найдено: 1 / 0 / -1
    stp     x1, x2, [x20, #8]        // номер первого, номер за последним
    str     x3, [x20, #24]           // число совпадений
    mov     x0, #0                   // передано
    b       .Logiprs_ret
.Logiprs_bad:
    mov     x0, #-1                  // битый запрос
.Logiprs_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret
odb_gitidx_prefix_range_s_end:

// inflate_head_s (срез 25а): разжать НАЧАЛО потока — не больше «сколько байт
// вывода нужно» — и отдать драйверу фактически дописанное.
// Поле 2 результата — разность inf_out и начала буфера: предел проверяется до
// записи, поэтому при -2 в буфер легло столько байт, сколько ядро успело, и
// драйверу нужно именно это число, а не вместимость.
    .align 4
    .global inflate_head_s
    .global inflate_head_s_end

inflate_head_s:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0                  // запрос
    ldr     x9, [x19]                // сжатый поток
    cbz     x9, .Lihs_bad
    ldr     x20, [x19, #32]          // адрес результата
    cbz     x20, .Lihs_bad
    ldr     x10, [x19, #16]          // буфер вывода
    cbz     x10, .Lihs_bad
    ldr     x1, [x19, #8]            // длина потока
    mov     x2, x10                  // буфер вывода
    ldr     w3, [x19, #24]           // сколько байт вывода нужно
    mov     x0, x9
    bl      inflate_lim
    str     x0, [x20]                // код (число байт, -1, -2)
    str     x9, [x20, #8]            // первый байт за zlib-потоком
    adrp    x10, inf_out
    add     x10, x10, :lo12:inf_out
    ldr     x11, [x10]               // сколько ядро реально дописало
    ldr     x12, [x19, #16]
    sub     x11, x11, x12
    str     x11, [x20, #16]
    adrp    x10, inf_err
    add     x10, x10, :lo12:inf_err
    ldrsw   x11, [x10]
    str     x11, [x20, #24]          // код ошибки со знаком
    mov     x0, #0                   // передано
    b       .Lihs_ret
.Lihs_bad:
    mov     x0, #-1                  // битый запрос
.Lihs_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret
inflate_head_s_end:

// delta_varint_s (срез 25а): varint формата дельты по смещению.
// x0 = 1 — разобрано, 0 — обрыв или переполнение 64 бит; при 0 в поле
// значения 0, а курсор — переданный (не сдвинут).
    .align 4
    .global delta_varint_s
    .global delta_varint_s_end

delta_varint_s:
    stp     x19, x20, [sp, #-32]!
    str     x30, [sp, #16]
    mov     x19, x0                  // запрос
    ldr     x20, [x19, #24]          // адрес результата
    ldr     x9, [x19]                // данные
    cbz     x9, .Ldvs_bad
    cbz     x20, .Ldvs_bad
    ldr     x1, [x19, #8]            // длина данных
    ldr     x2, [x19, #16]           // курсор
    mov     x0, x9
    bl      delta_varint_at
    str     x0, [x20]                // 1 — разобрано, 0 — нет
    stp     x1, x2, [x20, #8]        // значение, курсор за числом
    mov     x0, #0                   // передано
    b       .Ldvs_ret
.Ldvs_bad:
    mov     x0, #-1                  // битый запрос
.Ldvs_ret:
    ldr     x30, [sp, #16]
    ldp     x19, x20, [sp], #32
    ret
delta_varint_s_end:

    .section .note.GNU-stack,"",%progbits
