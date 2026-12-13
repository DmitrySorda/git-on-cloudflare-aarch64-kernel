// Хеш-таблица строк objects.idx и чтение объекта через неё.
// Слой работает только с буферами в памяти: системных вызовов и файлов здесь
// нет, состояния в .bss тоже — вся память вызывающего (таблица гнёзд и буфер
// тела), поэтому слой переносим на aarch64 и вызывается из C-обвязки.
//
// Порт x86-64 ядра (src/idxhash.asm основного проекта), символы 1:1;
// возвраты — по порядку в x0, x1, x2, x3:
//   odb_idx_hash_build: x0 = запрос {0: objects.idx, 8: длина, 16: таблица,
//                       24: число бит n}. Запись таблицы — 8 байт: смещение
//                       начала строки в байтах от начала индекса (u64) или
//                       -1 «пусто». Таблица целиком заполняется «пусто»,
//                       затем каждая корректная строка вставляется: гнездо —
//                       первые 8 байт SHA big-endian, младшие n бит;
//                       коллизии — линейное пробирование; сверка ключа —
//                       полное сравнение 40 байт. Повторный SHA второй раз не
//                       вставляется (остаётся первая строка). x0 = число
//                       вставленных строк; -1 — неверная строка индекса;
//                       -2 — таблица мала (вставка не нашла гнезда).
//   odb_idx_hash_find:  x0 = запрос {0: idx, 8: длина idx, 16: таблица,
//                       24: число бит n, 32: 40 hex}. x0 = 1 — найдено:
//                       x1 = тип, x2 = смещение, x3 = размер; 0 — объекта нет;
//                       -1 — запись таблицы не годна для этого индекса
//                       (таблица строилась не по нему).
//   odb_get_hashed:     x0 = запрос {0: idx, 8: длина idx, 16: 40 hex,
//                       24: callback чтения, 32: контекст, 40: буфер,
//                       48: вместимость, 56: таблица, 64: число бит n}.
//                       x0 = длина тела; -1 — неверный индекс; -4 — объекта
//                       нет (callback не вызывается); 0 — тело пустое;
//                       -2 — отказ callback или дочитано не столько, сколько
//                       просили; -3 — вместимость меньше размера (callback не
//                       вызывается). Callback — x0 = контекст, x1 = смещение,
//                       x2 = буфер, x3 = длина → x0 = сколько прочитано
//                       (отрицательное — отказ); зовётся через blr.
//   idxhash_slot:       x0 = 40 hex → x0 = первые 8 байт SHA как big-endian.
//                       Читает ровно 16 байт и меняет только x0, x1, x3, w2
//                       (как x86-64: RAX, RCX, RDX).
//   idx_line_end:       x0 = начало строки, x1 = конец данных → x0 = адрес
//                       за '\n' (или конец данных, если '\n' нет).
//
// В таблице хранится смещение начала строки, а не номер строки: поиск идёт к
// строке прямо по смещению без прохода по строкам. Перед разбором смещение
// проверяется: оно меньше длины данных и это начало строки (0 или байт перед
// ним '\n'). Хеш — первые 8 байт SHA как big-endian, младшие n бит; в индексе
// SHA записан hex, поэтому первые 16 hex-символов переводятся в это число
// (регистр букв на гнездо не влияет: сверка ключа идёт байтами).
//
// Callee-saved (x19-x28, fp, lr) на границе функций сохраняются. Байты за
// пределами переданных буферов не читаются: idx — до [idx, idx + длина),
// таблица — до ёмкости 2^n записей, тело — до [буфер, буфер + вместимость).
// Замена x86-64 rep stosq / repe cmpsb / repne scasb на побайтовые циклы
// (AArch64 строковых команд не имеет) результат не меняет.
// Little-endian (AArch64 LE).

    .text
    .align 4

// Таблица гнёзд по objects.idx: x0 = вставленных строк / -1 / -2.
    .global odb_idx_hash_build
    .global odb_idx_hash_build_end

odb_idx_hash_build:
    stp     x29, x30, [sp, #-96]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    stp     x25, x26, [sp, #64]
    stp     x27, x28, [sp, #80]
    ldr     x19, [x0]                // начало индекса
    ldr     x20, [x0, #8]
    add     x20, x19, x20            // конец данных
    ldr     x21, [x0, #16]           // таблица
    ldr     w22, [x0, #24]           // число бит n
    mov     x23, #1
    lsl     x23, x23, x22            // ёмкость 2^n записей
    sub     x23, x23, #1             // маска младших n бит
    mov     x9, #0                   // таблица целиком «пусто»
    add     x10, x23, #1
.Loihb_fill:
    cmp     x9, x10
    b.hs    .Loihb_fill_done
    mov     x11, #-1
    str     x11, [x21, x9, lsl #3]
    add     x9, x9, #1
    b       .Loihb_fill
.Loihb_fill_done:
    mov     x24, #0                  // вставленных строк
    mov     x25, x19                 // начало текущей строки
.Loihb_line:
    cmp     x25, x20
    b.hs    .Loihb_done              // строк не осталось
    mov     x0, x25
    mov     x1, x20
    bl      odb_idx_parse_line
    cbz     x0, .Loihb_bad           // неверная строка индекса
    mov     x26, x0                  // 40 hex текущей строки
    mov     x27, x25                 // её адрес: в гнездо пойдёт смещение
    bl      idxhash_slot
    and     x9, x0, x23              // гнездо
    mov     x10, #0                  // просмотрено гнёзд
.Loihb_probe:
    ldr     x11, [x21, x9, lsl #3]
    mov     x12, #-1
    cmp     x11, x12
    b.eq    .Loihb_insert            // свободное гнездо
    sub     x12, x20, x19            // длина данных
    cmp     x11, x12                 // смещение за данными: ключ не тот
    b.hs    .Loihb_next
    add     x12, x19, x11            // строка, записанная в гнезде
    mov     x13, #0
.Loihb_key:
    cmp     x13, #40
    b.hs    .Loihb_skip              // ключ целиком совпал: повторный SHA
    add     x14, x12, x13
    ldrb    w15, [x14]
    add     x14, x26, x13
    ldrb    w16, [x14]
    cmp     w15, w16
    b.ne    .Loihb_next              // ключ другой — линейное пробирование
    add     x13, x13, #1
    b       .Loihb_key
.Loihb_next:
    add     x10, x10, #1
    add     x9, x9, #1
    and     x9, x9, x23
    cmp     x10, x23
    b.ls    .Loihb_probe             // просмотрены ещё не все гнёзда
    b       .Loihb_small             // таблица мала
.Loihb_insert:
    sub     x11, x27, x19            // смещение начала строки
    str     x11, [x21, x9, lsl #3]
    add     x24, x24, #1
.Loihb_skip:
    mov     x0, x25
    mov     x1, x20
    bl      idx_line_end
    mov     x25, x0                  // начало следующей строки
    b       .Loihb_line
.Loihb_done:
    mov     x0, x24
    b       .Loihb_ret
.Loihb_bad:
    mov     x0, #-1
    b       .Loihb_ret
.Loihb_small:
    mov     x0, #-2
.Loihb_ret:
    ldp     x27, x28, [sp, #80]
    ldp     x25, x26, [sp, #64]
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #96
    ret
odb_idx_hash_build_end:

// Поиск строки по таблице: x0 = 1 / 0 / -1, поля — в x1, x2, x3.
    .align 4
    .global odb_idx_hash_find
    .global odb_idx_hash_find_end

odb_idx_hash_find:
    stp     x29, x30, [sp, #-96]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    stp     x25, x26, [sp, #64]
    stp     x27, x28, [sp, #80]
    ldr     x19, [x0]                // начало индекса
    ldr     x20, [x0, #8]
    add     x20, x19, x20            // конец данных
    ldr     x21, [x0, #16]           // таблица
    ldr     w22, [x0, #24]           // число бит n
    mov     x23, #1
    lsl     x23, x23, x22            // ёмкость 2^n записей
    sub     x23, x23, #1             // маска
    ldr     x24, [x0, #32]           // 40 hex запроса
    mov     x0, x24
    bl      idxhash_slot
    and     x28, x0, x23             // гнездо запроса: x9 не годится — его
    mov     x25, #0                  // портит odb_idx_parse_line в пробе
.Loihf_probe:
    add     x10, x28, x25
    and     x10, x10, x23            // гнездо с учётом пробирования
    ldr     x11, [x21, x10, lsl #3]  // смещение строки
    mov     x12, #-1
    cmp     x11, x12
    b.eq    .Loihf_none              // свободное гнездо: объекта нет
    sub     x12, x20, x19            // длина данных
    cmp     x11, x12
    b.hs    .Loihf_bad               // смещение за данными: таблица от другого
    cbz     x11, .Loihf_line         // 0 — начало первой строки
    sub     x12, x11, #1
    ldrb    w13, [x19, x12]
    cmp     w13, #10
    b.ne    .Loihf_bad               // перед смещением не '\n'
.Loihf_line:
    add     x0, x19, x11             // строка — сразу по смещению
    mov     x1, x20
    bl      odb_idx_parse_line
    cbz     x0, .Loihf_bad           // неверная строка индекса по пути
    mov     x26, x0                  // 40 hex строки
    mov     x27, x1                  // тип
    mov     x11, x2                  // смещение
    mov     x12, x3                  // размер
    mov     x13, #0
.Loihf_cmp:
    cmp     x13, #40
    b.hs    .Loihf_hit               // ключ целиком совпал
    add     x14, x26, x13
    ldrb    w15, [x14]
    add     x14, x24, x13
    ldrb    w16, [x14]
    cmp     w15, w16
    b.ne    .Loihf_next              // ключ другой — дальше по пробированию
    add     x13, x13, #1
    b       .Loihf_cmp
.Loihf_hit:
    mov     x0, #1
    mov     x1, x27                  // тип
    mov     x2, x11                  // смещение
    mov     x3, x12                  // размер
    b       .Loihf_ret
.Loihf_next:
    add     x25, x25, #1
    cmp     x25, x23
    b.ls    .Loihf_probe             // просмотрены ещё не все гнёзда
.Loihf_none:
    mov     x0, #0                   // объекта нет
    b       .Loihf_ret
.Loihf_bad:
    mov     x0, #-1
.Loihf_ret:
    ldp     x27, x28, [sp, #80]
    ldp     x25, x26, [sp, #64]
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #96
    ret
odb_idx_hash_find_end:

// Объект по 40 hex через таблицу: x0 = длина тела или -1 / -2 / -3 / -4.
    .align 4
    .global odb_get_hashed
    .global odb_get_hashed_end

odb_get_hashed:
    // Кадр: запрос odb_idx_hash_find (40 байт) — в [sp+72..sp+104].
    stp     x29, x30, [sp, #-112]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    str     x25, [sp, #64]
    mov     x19, x0                  // запрос odb_get с таблицей
    ldr     x9, [x19]
    str     x9, [sp, #72]
    ldr     x9, [x19, #8]
    str     x9, [sp, #80]
    ldr     x9, [x19, #56]
    str     x9, [sp, #88]            // таблица
    ldr     x9, [x19, #64]
    str     x9, [sp, #96]            // число бит n
    ldr     x9, [x19, #16]
    str     x9, [sp, #104]           // 40 hex
    add     x0, sp, #72
    bl      odb_idx_hash_find
    mov     x9, #-1
    cmp     x0, x9
    b.eq    .Loigh_bad               // неверная строка индекса
    cbz     x0, .Loigh_none          // объекта нет
    mov     x20, x3                  // размер из индекса
    ldr     x21, [x19, #48]          // вместимость
    cmp     x21, x20
    b.lo    .Loigh_small             // не влезло: тело не читается
    mov     x22, x2                  // смещение в objects.bin
    ldr     x23, [x19, #24]          // callback чтения
    ldr     x0, [x19, #32]           // контекст
    mov     x1, x22
    ldr     x2, [x19, #40]           // буфер
    mov     x3, x20
    blr     x23
    cmp     x0, #0
    b.lt    .Loigh_fail              // отказ callback
    cmp     x0, x20
    b.ne    .Loigh_fail              // дочитано не столько, сколько просили
    mov     x0, x20
    b       .Loigh_ret
.Loigh_none:
    mov     x0, #-4
    b       .Loigh_ret
.Loigh_bad:
    mov     x0, #-1
    b       .Loigh_ret
.Loigh_small:
    mov     x0, #-3
    b       .Loigh_ret
.Loigh_fail:
    mov     x0, #-2
.Loigh_ret:
    ldr     x25, [sp, #64]
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #112
    ret
odb_get_hashed_end:

// Первые 8 байт SHA как big-endian: x0 = 40 hex → x0 = это число.
// Читает ровно 16 байт и меняет только x1, x2, x3 (как x86-64: RAX, RCX, RDX).
    .align 4
    .global idxhash_slot
    .global idxhash_slot_end

idxhash_slot:
    mov     x1, #0                   // собираемое число
    mov     x3, #0                   // позиция в hex
.Lis_hex:
    ldrb    w2, [x0, x3]
    orr     w2, w2, #0x20            // 'A'-'F' считаем как строчные
    sub     w2, w2, #0x30            // '0'
    cmp     w2, #10
    b.lo    .Lis_digit
    sub     w2, w2, #39              // 'a' - '0' - 10
.Lis_digit:
    lsl     x1, x1, #4
    orr     x1, x1, x2
    add     x3, x3, #1
    cmp     x3, #16
    b.lo    .Lis_hex
    mov     x0, x1
    ret
idxhash_slot_end:

// Начало следующей строки: x0 = начало текущей, x1 = конец данных.
// x0 = адрес за '\n' (или конец данных, если '\n' нет). Меняет x0 и w2.
    .align 4
    .global idx_line_end
    .global idx_line_end_end

idx_line_end:
.Lile_loop:
    cmp     x0, x1
    b.hs    .Lile_end
    ldrb    w2, [x0]
    cmp     w2, #10                  // '\n'
    b.eq    .Lile_found
    add     x0, x0, #1
    b       .Lile_loop
.Lile_found:
    add     x0, x0, #1               // за найденным '\n'
    ret
.Lile_end:
    mov     x0, x1                   // '\n' нет: конец данных
    ret
idx_line_end_end:

    .section .note.GNU-stack,"",%progbits
