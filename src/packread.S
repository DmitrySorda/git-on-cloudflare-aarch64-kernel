// Чтение packfile: заголовок пака, заголовки записей и база дельты.
//
// Порт x86-64 ядра (src/packread.asm основного проекта), символы 1:1,
// контракты те же, регистры другие. Слой работает только с буферами в
// памяти: системных вызовов и файлов нет, состояния в .bss нет — каждая
// функция полностью определяется аргументами (проход по паку — курсором).
//
// Контракты (docs/CONTRACT.md основного проекта). Выходные значения
// отдаются по порядку x0, x1, x2, x3 — как в контракте x86-64:
//   pack_read_header:    x0 = пак, x1 = длина. x0 = 1 — заголовок верен:
//                        x1 = версия (2 или 3), x2 = число объектов;
//                        x0 = 0 — сигнатуры PACK нет, версия не 2/3 или
//                        длина меньше 32 байт (12 байт заголовка и 20 байт
//                        трейлера).
//   pack_next_header:    x0 = пак, x1 = конец данных, x2 = курсор (адрес
//                        первого байта заголовка записи). x0 = 1: x1 = тип
//                        записи (1 commit, 2 tree, 3 blob, 4 tag, 6
//                        OFS_DELTA, 7 REF_DELTA), x2 = размер из заголовка
//                        (для дельты — длина тела дельты), x3 = курсор сразу
//                        за заголовком; x0 = 0 — тип 0 или 5 либо заголовок
//                        не кончается до конца данных.
//   pack_read_ofs:       x0 = пак, x1 = конец данных, x2 = курсор (первый
//                        байт расстояния OFS_DELTA). x0 = 1: x1 = расстояние
//                        до базового объекта (положительное число, как в
//                        index-pack), x2 = курсор за числом; x0 = 0 — число
//                        не кончается до конца данных.
//   pack_read_ref_delta: x0 = пак, x1 = конец данных, x2 = курсор (первый
//                        байт SHA базы). x0 = 1: x1 = указатель на 20 байт
//                        SHA базы, x2 = курсор за ними; x0 = 0 — до конца
//                        данных меньше 20 байт.
//   pack_inflate_entry:  x0 = пак, x1 = граница записи (адрес первого байта
//                        следующей записи или трейлера), x2 = курсор (первый
//                        байт сжатого потока), x3 = буфер, x4 = вместимость.
//                        x0 = число байт тела; -1 — ошибка формата (код в
//                        inf_err); -2 — тело не влезло в вместимость; -3 —
//                        курсор за границей. x1 = адрес первого байта за
//                        zlib-потоком (он же граница следующей записи;
//                        значение имеет смысл при x0 >= 0). Читаются только
//                        байты [курсор, граница): байты между концом потока
//                        и границей не читаются.
//
// Формат — gitformat-pack. Заголовок пака: сигнатура «PACK», версия и число
// объектов big-endian. Заголовок записи: тип в битах 4..6 первого байта,
// размер — 7-битными группами, младшие 4 бита в первом байте; для дельты это
// длина несжатого тела дельты. Расстояние OFS_DELTA кодируется теми же
// группами, но перед прибавлением следующей группы к накопленному числу
// прибавляется единица и делается сдвиг на 7 (get_delta_base в git), поэтому
// расстояние восстанавливается как разность смещений запись-база.
//
// Регистры: pack_read_header, pack_next_header, pack_read_ofs и
// pack_read_ref_delta листовые — меняют только x0-x9, кадр не открывают.
// pack_inflate_entry вызывает inflate_lim через bl (кадр 16 байт под lr);
// указатель за потоком inflate_lim отдаёт в x9 — та же договорённость, что в
// харнессе и дифференциале модуля inflate. Callee-saved (x19-x28, fp, lr) на
// границе функций сохраняются. Little-endian (AArch64 LE).

    .text
    .align 4

// Заголовок пака: x0 = 1 / 0, x1 = версия, x2 = число объектов.
    .global pack_read_header
    .global pack_read_header_end

pack_read_header:
    cmp     x1, #32                  // 12 байт заголовка плюс 20 байт трейлера
    b.lo    .Lprh_bad
    ldr     w3, [x0]
    movz    w4, #0x4150              // 'PACK' little-endian dword
    movk    w4, #0x4B43, lsl #16
    cmp     w3, w4
    b.ne    .Lprh_bad
    ldr     w1, [x0, #4]
    rev     w1, w1                   // версия big-endian
    cmp     w1, #2
    b.eq    .Lprh_version_ok
    cmp     w1, #3
    b.ne    .Lprh_bad
.Lprh_version_ok:
    ldr     w2, [x0, #8]
    rev     w2, w2                   // число объектов big-endian
    mov     x0, #1
    ret
.Lprh_bad:
    mov     x0, #0
    ret
pack_read_header_end:

// Заголовок записи: x0 = 1 / 0, x1 = тип, x2 = размер, x3 = курсор.
    .align 4
    .global pack_next_header
    .global pack_next_header_end

pack_next_header:
    mov     x3, x2                   // курсор
    cmp     x3, x1
    b.hs    .Lpnh_bad                // заголовка нет: курсор на конце данных
    ldrb    w4, [x3]
    add     x3, x3, #1
    lsr     w5, w4, #4
    and     w5, w5, #7               // три бита типа
    cbz     w5, .Lpnh_bad            // тип 0 недопустим
    cmp     w5, #5
    b.eq    .Lpnh_bad                // тип 5 зарезервирован
    and     x6, x4, #0x0F            // младшие 4 бита размера
    mov     w7, #4                   // сдвиг следующей группы
.Lpnh_more:
    tbz     w4, #7, .Lpnh_done
    cmp     x3, x1
    b.hs    .Lpnh_bad                // продолжение за концом данных
    ldrb    w4, [x3]
    add     x3, x3, #1
    and     x8, x4, #0x7F            // семь бит группы
    lsl     x8, x8, x7
    orr     x6, x6, x8
    add     w7, w7, #7
    b       .Lpnh_more
.Lpnh_done:
    mov     x0, #1
    mov     x1, x5
    mov     x2, x6
    ret
.Lpnh_bad:
    mov     x0, #0
    ret
pack_next_header_end:

// Расстояние OFS_DELTA: x0 = 1 / 0, x1 = расстояние, x2 = курсор.
    .align 4
    .global pack_read_ofs
    .global pack_read_ofs_end

pack_read_ofs:
    mov     x3, x2                   // курсор
    cmp     x3, x1
    b.hs    .Lpro_bad                // числа нет: курсор на конце данных
    ldrb    w4, [x3]
    add     x3, x3, #1
    and     x5, x4, #0x7F            // младшая группа
    tbz     w4, #7, .Lpro_done
.Lpro_more:
    add     x5, x5, #1               // между группами прибавляется единица
    lsl     x5, x5, #7
    cmp     x3, x1
    b.hs    .Lpro_bad                // продолжение за концом данных
    ldrb    w4, [x3]
    add     x3, x3, #1
    and     x6, x4, #0x7F            // следующая группа
    orr     x5, x5, x6
    tbnz    w4, #7, .Lpro_more
.Lpro_done:
    mov     x0, #1
    mov     x1, x5
    mov     x2, x3
    ret
.Lpro_bad:
    mov     x0, #0
    ret
pack_read_ofs_end:

// SHA базы REF_DELTA: x0 = 1 / 0, x1 = 20 байт, x2 = курсор.
    .align 4
    .global pack_read_ref_delta
    .global pack_read_ref_delta_end

pack_read_ref_delta:
    cmp     x2, x1
    b.hi    .Lprd_bad                // курсор за концом данных
    sub     x3, x1, x2
    cmp     x3, #20
    b.lo    .Lprd_bad                // до конца данных меньше 20 байт
    mov     x1, x2
    add     x2, x2, #20
    mov     x0, #1
    ret
.Lprd_bad:
    mov     x0, #0
    ret
pack_read_ref_delta_end:

// Сжатое тело записи: x0 = 1 / 0 ... см. контракт в шапке.
    .align 4
    .global pack_inflate_entry
    .global pack_inflate_entry_end

pack_inflate_entry:
    cmp     x2, x1
    b.hi    .Lpie_far                // курсор за границей записи
    sub     x9, x1, x2               // сколько байт до границы
    mov     x1, x9                   // длина сжатого потока
    mov     x0, x2                   // сжатый поток
    mov     x2, x3                   // буфер вывода
    mov     w3, w4                   // вместимость буфера
    stp     x29, x30, [sp, #-16]!
    bl      inflate_lim
    ldp     x29, x30, [sp], #16
    mov     x1, x9                   // первый байт за zlib-потоком
    ret
.Lpie_far:
    mov     x0, #-3
    ret
pack_inflate_entry_end:

// Константы формата пака для make check-tables: в x86-64 ядре они зашиты в
// код (сравнение с dword 'PACK' и порог длины пака), здесь выписаны таблицей,
// чтобы сверять их побайтово.
//   'PACK' как dword little-endian и наименьшая допустимая длина пака
//   (12 байт заголовка плюс 20 байт трейлера).
    .section .rodata
    .align 4
    .global packread_consts
packread_consts:
    .word 0x4B434150, 32

    .section .note.GNU-stack,"",%progbits
