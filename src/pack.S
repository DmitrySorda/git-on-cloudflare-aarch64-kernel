// Сборка packfile: заголовок пака, заголовок записи, запись объекта, запись
// OFS-дельты и трейлер SHA-1.
//
// Порт x86-64 ядра (src/pack.asm основного проекта), символы 1:1:
//   pack_header:        w0 = число объектов, x1 = буфер. x0 = 12 — сигнатура
//                       PACK, версия 2, число объектов big-endian.
//   pack_obj_header:    w0 = тип, w1 = размер, x2 = буфер.
//                       x0 = длина заголовка: (тип << 4) | младшие 4 бита
//                       размера, затем 7-битные группы (старший бит —
//                       продолжение).
//   pack_entry:         w0 = тип (1 commit, 2 tree, 3 blob, 4 tag),
//                       w1 = размер данных, x2 = данные, x3 = буфер.
//                       x0 = записано байт: varint-заголовок плюс тело —
//                       наш deflate (zlib-поток с adler32 внутри).
//   pack_entry_delta:   w0 = размер дельты (несжатой), w1 = расстояние до
//                       базового объекта в паке, x2 = данные дельты,
//                       x3 = буфер. x0 = записано байт; тип записи 6
//                       (OFS_DELTA), расстояние — своей схемой git
//                       (ofs_delta_distance), тело — deflate дельты.
//   pack_trailer:       x0 = начало пака, x1 = длина пака, x2 = буфер 20 байт.
//                       x0 = 20: SHA-1 всего пака (как git, big-endian).
//
// Тела объектов и дельт упаковываются нашим deflate: по формату git тело
// записи всегда zlib-поток, поэтому байты записи зависят и от сжатия.
//
// Регистры: pack_header и pack_obj_header — листовые, меняют только x0-x6.
// pack_entry/pack_entry_delta держат состояние в x19-x23 и кадре стека,
// pack_trailer — только lr в кадре. Callee-saved (x19-x28, fp, lr) на границе
// функций сохраняются. Little-endian (AArch64 LE).

    .text
    .align 4

    .global pack_header
    .global pack_header_end

pack_header:
    mov     w2, #0x50                // 'P'
    strb    w2, [x1]
    mov     w2, #0x41                // 'A'
    strb    w2, [x1, #1]
    mov     w2, #0x43                // 'C'
    strb    w2, [x1, #2]
    mov     w2, #0x4B                // 'K'
    strb    w2, [x1, #3]
    mov     w2, #2                   // версия 2, старший байт первым
    lsl     w2, w2, #24
    str     w2, [x1, #4]
    rev     w2, w0                   // число объектов big-endian
    str     w2, [x1, #8]
    mov     w0, #12
    ret
pack_header_end:

// Заголовок объекта: (тип << 4) | младшие 4 бита размера, затем 7-битные
// группы. Меняет w3, w4, w5, x6.
    .align 4
    .global pack_obj_header
    .global pack_obj_header_end

pack_obj_header:
    lsl     w3, w0, #4
    and     w4, w1, #0x0F
    orr     w3, w3, w4
    lsr     w5, w1, #4               // остаток размера
    mov     x6, #0
.Lpoh_more:
    cbz     w5, .Lpoh_last
    orr     w3, w3, #0x80            // группа с продолжением
    strb    w3, [x2, x6]
    add     x6, x6, #1
    and     w3, w5, #0x7F
    lsr     w5, w5, #7
    b       .Lpoh_more
.Lpoh_last:
    strb    w3, [x2, x6]
    add     x0, x6, #1
    ret
pack_obj_header_end:

    .align 4
    .global pack_entry
    .global pack_entry_end

pack_entry:
    stp     x29, x30, [sp, #-48]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    mov     x19, x3                  // куда пишем
    mov     x20, x2                  // данные
    mov     w21, w1                  // размер данных
    mov     x2, x19
    bl      pack_obj_header
    mov     x22, x0                  // длина заголовка
    mov     x0, x20
    mov     x1, x21
    add     x2, x19, x22
    bl      deflate_dyn              // тело: наш deflate
    add     x0, x22, x0
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #48
    ret
pack_entry_end:

    .align 4
    .global pack_entry_delta
    .global pack_entry_delta_end

pack_entry_delta:
    stp     x29, x30, [sp, #-64]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    mov     x19, x3                  // куда пишем
    mov     x20, x2                  // данные дельты
    mov     w21, w0                  // размер дельты
    mov     w23, w1                  // расстояние до базового объекта
    mov     x2, x19
    mov     w0, #6                   // тип OFS_DELTA
    mov     w1, w21
    bl      pack_obj_header
    mov     x22, x0
    mov     w0, w23                  // расстояние: схема git
    add     x1, x19, x22
    bl      ofs_delta_distance
    add     x22, x22, x0
    mov     x0, x20
    mov     x1, x21
    add     x2, x19, x22
    bl      deflate_dyn              // тело записи — сжатая дельта
    add     x0, x22, x0
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #64
    ret
pack_entry_delta_end:

// Трейлер: SHA-1 всего пака. Аргументы уже в нужных регистрах для sha1.
    .align 4
    .global pack_trailer
    .global pack_trailer_end

pack_trailer:
    stp     x29, x30, [sp, #-16]!
    bl      sha1
    mov     w0, #20
    ldp     x29, x30, [sp], #16
    ret
pack_trailer_end:

// Константы формата пака для make check-tables: в x86-64 ядре они зашиты в
// код, здесь выписаны таблицей, чтобы сверять их побайтово.
//   'PACK' как dword little-endian, версия 2 (0x02000000), длина заголовка
//   пака 12, сдвиг типа в заголовке записи 4, тип записи OFS_DELTA 6.
    .section .rodata
    .align 4
    .global pack_consts
pack_consts:
    .word 0x4B434150, 0x02000000, 12, 4, 6

    .section .note.GNU-stack,"",%progbits