// inflate: разжатие потоков zlib (RFC 1950/1951). Порт x86-64 ядра
// (src/inflate.asm основного проекта) 1:1 по символам, аргументам и кодам
// ошибок: блоки BTYPE=00/01/10, обрезка, NLEN, коды Хаффмана, расстояния,
// Adler-32, быстрые таблицы разбора на 9 бит.
//
// Контракты (x0/x1/x2 вместо RDI/RSI/RDX):
//   inflate:      x0 = сжатый поток, x1 = длина потока, x2 = буфер вывода.
//                 x0 = число записанных байт; -1 — ошибка формата (код в
//                 inf_err); x9 = адрес первого байта за zlib-потоком
//                 (аналог R9 в x86-64 ядре, заполняется только при успехе).
//   inflate_lim:  то же плюс w3 = вместимость буфера вывода. x0 = число байт;
//                 -1 — ошибка формата; -2 — вывод не влез (inf_err = 9,
//                 предел проверяется ДО записи за границу).
//   get_bits:     w0 = число бит (1..31) -> w0 = биты, младший бит первым.
//   huff_decode:  x0 = счётчики длин (16 dword), x1 = символы в каноническом
//                 порядке -> w0 = символ (0 при ошибке).
//   inf_fixed_tables / inf_dynamic_tables: строят таблицы в .bss.
//   inf_stored:   блок BTYPE=00 от текущей битовой позиции.
//   inf_copy_match: w0 = длина, w1 = расстояние (копирование с перекрытием).
//   inf_fast_build: x0 = счётчики (16 dword, индексы 1..15), x1 = символы
//                 (dword, канонический порядок), x2 = таблица на 512 записей
//                 по 4 байта (символ в младших 16 битах, длина кода в битах
//                 16..23, 0 — длиннее 9 бит). w0 = 1; 0 — счётчики
//                 переполняют равенство Крафта (таблица обнуляется).
//   inf_fast_decode: x0 = таблица, x1 = символы, x2 = счётчики -> w0 = символ;
//                 -1 — код не найден (inf_err = 5) или вход исчерпан (4).
//   inf_peek:     w0 = до 9 бит потока (младший первым), w1 = сколько их
//                 реально есть; биты не расходуются.
//   inf_skip:     w0 = сколько бит израсходовать (при исчерпании ставит
//                 inf_err = 4 и тратит остаток).
//
// Коды ошибок inf_err: 1 — заголовок zlib, 2 — BTYPE=3, 3 — NLEN не равен
// ~LEN, 4 — вход исчерпан, 5 — неверный код Хаффмана, 6 — расстояние дальше
// начала вывода, 7 — не совпал Adler-32, 8 — сломанный заголовок
// динамического блока, 9 — вывод не влез в предел inflate_lim (возврат -2).
//
// Состояние — в .bss, как в x86-64: inf_in, inf_in_end, inf_acc, inf_cnt,
// inf_out, inf_out_start, inf_out_end, inf_err (+ таблицы и рабочие массивы).
// Биты читаются младшим первым; коды Хаффмана собираются старшим битом
// первым, как требует DEFLATE. Инвариант: биты выше inf_cnt в inf_acc нулевые,
// поэтому inf_peek/inf_skip догружают байты сдвигом на inf_cnt и логическим
// ИЛИ; после просмотра inf_cnt может быть больше 8 (до 16).
//
// Отличие от x86-64 (только скорость, не результат): обращение восьми бит в
// inf_fast_build делается командой rbit, а не таблицей inf_rev8; блок
// BTYPE=00 копируется по 8 байт и хвостом (в x86-64 там rep movsq + rep
// movsb). Байты потока и коды ошибок при этом совпадают с x86-64 ядром —
// это проверяет make diff-x86.
//
// Горячий цикл символов: всё состояние в регистрах, совпадение (добавочные
// биты длины, код расстояния, добавочные биты расстояния и копирование)
// разбирается там же, без bl и без похода в .bss (x86-64 ядро делает так же
// срезом 25а). Раскладка: x19 = начало вывода, x20 = быстрая таблица
// литералов и длин, x21 = аккумулятор бит, x22 = сколько в нём бит, x23 =
// указатель вывода, x24 = указатель входа, x25 = конец входа, x26 = предел
// вывода минус 258, x27 = быстрая таблица расстояний, w28 = символ. Точный
// путь (.Lif_sym_slow) живёт в .bss и работает прежним кодом.
//   Стек: inflate 192 байта (в хвосте кадра — адреса таблиц для точного пути
//   и снимок состояния для отката), inf_dynamic_tables 48, остальные точечно.

    .section .rodata
    .align 4
// Порядок полей алфавита кодов длин (RFC 1951, раздел 3.2.7).
    .global inf_cl_order
inf_cl_order:
    .byte 16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15

    .section .bss
    .align 6
// Быстрые таблицы разбора кодов (512 записей по 4 байта) — как в x86-64.
inf_fast_lit:   .space 512 * 4
inf_fast_dist:  .space 512 * 4
    .global inf_in
inf_in:         .quad 0
    .global inf_in_end
inf_in_end:     .quad 0
    .global inf_acc
inf_acc:        .quad 0
    .global inf_cnt
inf_cnt:        .quad 0
    .global inf_out
inf_out:        .quad 0
    .global inf_out_start
inf_out_start:  .quad 0
    .global inf_out_end
inf_out_end:    .quad 0
    .global inf_err
inf_err:        .word 0
    .global inf_final
inf_final:      .word 0
inf_lit_counts: .space 16 * 4
inf_dist_counts:.space 16 * 4
inf_lit_sym:    .space 288 * 4
inf_dist_sym:   .space 30 * 4
inf_lens:       .space 288
inf_dyn_lens:   .space 320
inf_idx:        .space 17 * 4
inf_cl_counts:  .space 16 * 4
inf_cl_sym:     .space 19 * 4
inf_cl_lens:    .space 19
inf_fast_ok:    .word 0             // 1 — быстрые таблицы построены
inf_ncl:        .word 0
fx_len:         .word 0

    .text
    .align 4

// --- битовый вход --------------------------------------------------------
// get_bits: w0 = сколько бит -> w0 = значение (младший бит первым). Быстрый
// путь: если в аккумуляторе уже есть эти биты, значение снимается двумя
// сдвигами; иначе — цикл по биту с догрузкой байтов (при исчерпании входа
// inf_err = 4). Меняет x0-x9.
    .global get_bits
    .global get_bits_end
get_bits:
    mov     x9, x0
    adrp    x1, inf_cnt
    add     x1, x1, :lo12:inf_cnt
    ldr     x2, [x1]
    cmp     x2, x9
    b.lo    .Lgb_slow
    adrp    x3, inf_acc
    add     x3, x3, :lo12:inf_acc
    ldr     x4, [x3]
    lsr     x5, x4, x9              // аккумулятор без снятых бит
    str     x5, [x3]
    lsl     x5, x5, x9
    sub     x0, x4, x5              // снятые биты — младшие x9
    sub     x2, x2, x9
    str     x2, [x1]
    ret
.Lgb_slow:
    mov     x8, #0
    mov     x0, #0
.Lgb_loop:
    cbz     x9, .Lgb_done
    ldr     x2, [x1]
    cbnz    x2, .Lgb_have
    adrp    x3, inf_in
    add     x3, x3, :lo12:inf_in
    ldr     x4, [x3]
    adrp    x5, inf_in_end
    add     x5, x5, :lo12:inf_in_end
    ldr     x6, [x5]
    cmp     x4, x6
    b.hs    .Lgb_short
    ldrb    w7, [x4]
    add     x4, x4, #1
    str     x4, [x3]
    adrp    x3, inf_acc
    add     x3, x3, :lo12:inf_acc
    str     x7, [x3]
    mov     x2, #8
    str     x2, [x1]
    b       .Lgb_have
.Lgb_short:
    adrp    x3, inf_err
    add     x3, x3, :lo12:inf_err
    mov     w4, #4
    str     w4, [x3]
.Lgb_have:
    adrp    x3, inf_acc
    add     x3, x3, :lo12:inf_acc
    ldr     x4, [x3]
    and     x4, x4, #1
    lsl     x4, x4, x8
    orr     x0, x0, x4
    ldr     x4, [x3]
    lsr     x4, x4, #1
    str     x4, [x3]
    ldr     x2, [x1]
    sub     x2, x2, #1
    str     x2, [x1]
    add     x8, x8, #1
    sub     x9, x9, #1
    b       .Lgb_loop
.Lgb_done:
    ret
get_bits_end:

// huff_decode: каноническое декодирование по счётчикам длин — бит за битом,
// как в puff. x0 = счётчики, x1 = символы -> w0 = символ (0 при ошибке).
// x0/x1 переживают вызов get_bits (сохраняются на стек).
    .global huff_decode
    .global huff_decode_end
// Регистры: x0 = счётчики, x1 = символы, x9 = аккумулятор, x16 = сколько в
// нём бит, x19 = указатель входа, x20 = конец входа, x14/x15/x17 = адреса
// inf_acc, inf_cnt, inf_in, x2 = адрес inf_err.
huff_decode:
    stp     x29, x30, [sp, #-48]!
    stp     x19, x20, [sp, #16]
    adrp    x14, inf_acc
    add     x14, x14, :lo12:inf_acc
    ldr     x9, [x14]                // аккумулятор бит
    adrp    x15, inf_cnt
    add     x15, x15, :lo12:inf_cnt
    ldr     x16, [x15]               // сколько в нём бит
    adrp    x17, inf_in
    add     x17, x17, :lo12:inf_in
    ldr     x19, [x17]               // указатель входа
    adrp    x20, inf_in_end
    add     x20, x20, :lo12:inf_in_end
    ldr     x20, [x20]               // конец входа
    adrp    x2, inf_err
    add     x2, x2, :lo12:inf_err
    mov     w10, #0                  // код
    mov     w11, #0                  // первый код этой длины
    mov     w12, #0                  // индекс в массиве символов
    mov     w13, #1                  // длина
.Lhd_loop:
    ldr     w4, [x2]
    cbnz    w4, .Lhd_err
    // один бит: то же, что get_bits(1), но без вызова
    cbnz    x16, .Lhd_take
    cmp     x19, x20                 // бит нет: есть ли байт во входе
    b.hs    .Lhd_short
    ldrb    w4, [x19]
    add     x19, x19, #1
    mov     x9, x4                   // аккумулятор = прочитанный байт
    mov     x16, #8
    b       .Lhd_take
.Lhd_short:
    mov     w4, #4                   // вход исчерпан: inf_err = 4
    str     w4, [x2]
.Lhd_take:
    and     w4, w9, #1
    lsr     x9, x9, #1
    sub     x16, x16, #1
    lsl     w10, w10, #1
    orr     w10, w10, w4
    ldr     w5, [x0, w13, uxtw #2]   // сколько кодов этой длины
    sub     w4, w10, w11
    cmp     w4, w5
    b.lo    .Lhd_found
    add     w12, w12, w5
    add     w11, w11, w5
    lsl     w11, w11, #1
    add     w13, w13, #1
    cmp     w13, #15
    b.ls    .Lhd_loop
    mov     w4, #5                   // кода нет: inf_err = 5
    str     w4, [x2]
.Lhd_err:
    mov     w0, #0
    b       .Lhd_ret
.Lhd_found:
    add     w4, w12, w4
    ldr     w0, [x1, w4, uxtw #2]
.Lhd_ret:
    str     x9, [x14]                // состояние битового входа — обратно в .bss
    str     x16, [x15]
    str     x19, [x17]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #48
    ret
huff_decode_end:

// inf_peek: w0 = до 9 бит потока (младший бит первым), w1 = сколько их
// реально есть (0..9). Биты не расходуются; за inf_in_end не читается.
    .global inf_peek
    .global inf_peek_end
inf_peek:
    adrp    x1, inf_cnt
    add     x1, x1, :lo12:inf_cnt
.Lpk_fill:
    ldr     x2, [x1]
    cmp     x2, #9
    b.hs    .Lpk_have
    adrp    x3, inf_in
    add     x3, x3, :lo12:inf_in
    ldr     x4, [x3]
    adrp    x5, inf_in_end
    add     x5, x5, :lo12:inf_in_end
    ldr     x6, [x5]
    cmp     x4, x6
    b.hs    .Lpk_have
    ldrb    w7, [x4]
    add     x4, x4, #1
    str     x4, [x3]
    lsl     x7, x7, x2
    adrp    x3, inf_acc
    add     x3, x3, :lo12:inf_acc
    ldr     x8, [x3]
    orr     x8, x8, x7
    str     x8, [x3]
    add     x2, x2, #8
    str     x2, [x1]
    b       .Lpk_fill
.Lpk_have:
    adrp    x3, inf_acc
    add     x3, x3, :lo12:inf_acc
    ldr     x0, [x3]
    and     x0, x0, #0x1FF
    ldr     x1, [x1]
    mov     w2, #9
    cmp     x1, #9
    csel    w1, w2, w1, hs
    ret
inf_peek_end:

// inf_skip: w0 = сколько бит израсходовать; при исчерпании входа inf_err = 4,
// и тратится столько, сколько осталось.
    .global inf_skip
    .global inf_skip_end
inf_skip:
    adrp    x1, inf_cnt
    add     x1, x1, :lo12:inf_cnt
    mov     x8, x0
.Lsk_fill:
    ldr     x2, [x1]
    cmp     x2, x8
    b.hs    .Lsk_take
    adrp    x3, inf_in
    add     x3, x3, :lo12:inf_in
    ldr     x4, [x3]
    adrp    x5, inf_in_end
    add     x5, x5, :lo12:inf_in_end
    ldr     x6, [x5]
    cmp     x4, x6
    b.hs    .Lsk_short
    ldrb    w7, [x4]
    add     x4, x4, #1
    str     x4, [x3]
    lsl     x7, x7, x2
    adrp    x3, inf_acc
    add     x3, x3, :lo12:inf_acc
    ldr     x9, [x3]
    orr     x9, x9, x7
    str     x9, [x3]
    add     x2, x2, #8
    str     x2, [x1]
    b       .Lsk_fill
.Lsk_short:
    adrp    x3, inf_err
    add     x3, x3, :lo12:inf_err
    mov     w4, #4
    str     w4, [x3]
.Lsk_take:
    ldr     x2, [x1]
    cmp     x2, x8
    b.hs    .Lsk_shift
    mov     x8, x2                  // бит меньше, чем просили: тратим остаток
.Lsk_shift:
    adrp    x3, inf_acc
    add     x3, x3, :lo12:inf_acc
    ldr     x4, [x3]
    lsr     x4, x4, x8
    str     x4, [x3]
    sub     x2, x2, x8
    str     x2, [x1]
    ret
inf_skip_end:

// --- быстрые таблицы разбора (9 бит) -------------------------------------
// inf_fast_build: раскладывает канонические коды в таблицу 512 записей по
// 4 байта (по записи на каждое 9-битное значение). Запись: младшие 16 бит —
// символ, биты 16..23 — длина кода L, остальное нули. Код длины L < 9 занимает
// записи s = rev9(код << (9 - L)) + t * (1 << L) — блок с шагом 1 << L.
// При L > 9 записи не заполняются (длина 0 — медленный путь).
// w0 = 1; 0 — счётчики переполняют Крафта (таблица обнуляется).
    .global inf_fast_build
    .global inf_fast_build_end
inf_fast_build:
    mov     x10, #0                 // код
    mov     x11, #0                 // индекс в массиве символов
    mov     w12, #1                 // длина кода
    mov     x13, x2                 // таблица: обнулить целиком
    movi    v0.4s, #0
    mov     x14, #64
.Lfb_zero:
    stp     q0, q0, [x13], #32       // 8 записей нулём за инструкцию
    subs    x14, x14, #1
    b.ne    .Lfb_zero
.Lfb_len:
    ldr     w3, [x0, w12, uxtw #2]  // сколько кодов этой длины
    mov     w4, #1
    lsl     w4, w4, w12             // предел Крафта: 1 << длина
    add     x5, x10, x3
    cmp     x5, x4
    b.hi    .Lfb_overflow
    cbz     w3, .Lfb_next_len
.Lfb_sym:
    add     x13, x1, x11, lsl #2
    ldrh    w6, [x13]               // символ
    cmp     w12, #9
    b.hi    .Lfb_long
    and     w7, w10, #0xFF
    rbit    w7, w7
    lsr     w7, w7, #24             // rev8(младший байт кода)
    lsl     w7, w7, #8
    lsr     w8, w10, #8
    lsl     w8, w8, #7              // 0x80, если девятый бит кода установлен
    orr     w7, w7, w8              // rev16(код)
    mov     w8, #16
    sub     w8, w8, w12
    lsr     w7, w7, w8              // первая запись: rev9(код << (9 - длина))
    mov     w8, #1
    lsl     w8, w8, w12             // шаг: 1 << длина
    lsl     w9, w12, #16
    orr     w9, w6, w9              // запись: символ | длина << 16
.Lfb_fill:
    str     w9, [x2, w7, uxtw #2]
    add     w7, w7, w8
    cmp     w7, #512
    b.lo    .Lfb_fill
.Lfb_long:
    add     x10, x10, #1            // следующий канонический код
    add     x11, x11, #1
    sub     w3, w3, #1
    cbnz    w3, .Lfb_sym
.Lfb_next_len:
    lsl     x10, x10, #1            // первый код следующей длины
    add     w12, w12, #1
    cmp     w12, #15
    b.ls    .Lfb_len
    mov     w0, #1
    ret
.Lfb_overflow:
    mov     x13, x2                 // записи до места ошибки уже заполнены
    movi    v0.4s, #0
    mov     x14, #64
.Lfb_zero2:
    stp     q0, q0, [x13], #32
    subs    x14, x14, #1
    b.ne    .Lfb_zero2
    mov     w0, #0
    ret
inf_fast_build_end:

// inf_fast_decode: x0 = таблица, x1 = символы, x2 = счётчики длин.
// w0 = символ; -1 — код не найден (inf_err = 5) или вход исчерпан (4).
// Медленный путь — канонический huff_decode с НЕизрасходованными битами
// (запись с длиной 0: код длиннее 9 бит или хвост короче 9 бит).
    .global inf_fast_decode
    .global inf_fast_decode_end
inf_fast_decode:
    stp     x29, x30, [sp, #-16]!   // lr: медленный путь зовёт huff_decode
    mov     x10, x0                  // таблица
    mov     x11, x1                  // символы
    mov     x12, x2                  // счётчики длин
    adrp    x13, inf_cnt
    add     x13, x13, :lo12:inf_cnt
.Lfd_fill:
    ldr     x3, [x13]
    cmp     x3, #9
    b.hs    .Lfd_have
    adrp    x4, inf_in
    add     x4, x4, :lo12:inf_in
    ldr     x5, [x4]
    adrp    x6, inf_in_end
    add     x6, x6, :lo12:inf_in_end
    ldr     x7, [x6]
    cmp     x5, x7
    b.hs    .Lfd_slow                 // вход исчерпан — медленный путь
    ldrb    w8, [x5]
    add     x5, x5, #1
    str     x5, [x4]
    lsl     x8, x8, x3
    adrp    x4, inf_acc
    add     x4, x4, :lo12:inf_acc
    ldr     x9, [x4]
    orr     x9, x9, x8
    str     x9, [x4]
    add     x3, x3, #8
    str     x3, [x13]
    b       .Lfd_fill
.Lfd_have:
    adrp    x4, inf_acc
    add     x4, x4, :lo12:inf_acc
    ldr     x3, [x4]
    and     x3, x3, #0x1FF
    ldr     w5, [x10, x3, lsl #2]   // запись таблицы для этих 9 бит
    lsr     w6, w5, #16
    and     w6, w6, #0xFF           // длина кода
    cbz     w6, .Lfd_slow
    ldr     x7, [x4]
    lsr     x7, x7, x6              // израсходовать длину кода
    str     x7, [x4]
    ldr     x7, [x13]
    sub     x7, x7, x6
    str     x7, [x13]
    and     w0, w5, #0xFFFF
    ldp     x29, x30, [sp], #16
    ret
.Lfd_slow:
    mov     x0, x12                  // счётчики длин
    mov     x1, x11                  // символы (биты не тронуты)
    bl      huff_decode
    adrp    x4, inf_err
    add     x4, x4, :lo12:inf_err
    ldr     w5, [x4]
    cbnz    w5, .Lfd_err
    ldp     x29, x30, [sp], #16
    ret
.Lfd_err:
    mov     w0, #-1
    ldp     x29, x30, [sp], #16
    ret
inf_fast_decode_end:

// --- таблицы фиксированного блока ---------------------------------------
// Длины литералов 0..287 по RFC 1951: 0..143 — 8, 144..255 — 9, 256..279 — 7,
// 280..287 — 8. Расстояния — тридцать пятибитных кодов.
    .global inf_fixed_tables
    .global inf_fixed_tables_end
inf_fixed_tables:
    adrp    x0, inf_lens
    add     x0, x0, :lo12:inf_lens
    mov     w1, #0
.Lft_lens:
    cmp     w1, #144
    b.lo    .Lft_l8
    cmp     w1, #256
    b.lo    .Lft_l9
    cmp     w1, #280
    b.lo    .Lft_l7
    mov     w2, #8                   // 280..287
    b       .Lft_store
.Lft_l8:
    mov     w2, #8
    b       .Lft_store
.Lft_l9:
    mov     w2, #9
    b       .Lft_store
.Lft_l7:
    mov     w2, #7
.Lft_store:
    strb    w2, [x0, w1, uxtw]
    add     w1, w1, #1
    cmp     w1, #288
    b.lo    .Lft_lens
    // счётчики длин
    adrp    x3, inf_lit_counts
    add     x3, x3, :lo12:inf_lit_counts
    mov     x4, #4
.Lft_zero_lit:
    stp     xzr, xzr, [x3], #16
    subs    x4, x4, #1
    b.ne    .Lft_zero_lit
    adrp    x3, inf_lit_counts
    add     x3, x3, :lo12:inf_lit_counts
    mov     w1, #0
.Lft_count:
    ldrb    w2, [x0, w1, uxtw]
    ldr     w4, [x3, w2, uxtw #2]
    add     w4, w4, #1
    str     w4, [x3, w2, uxtw #2]
    add     w1, w1, #1
    cmp     w1, #288
    b.lo    .Lft_count
    // индексы начала символов каждой длины
    adrp    x5, inf_idx
    add     x5, x5, :lo12:inf_idx
    mov     w1, #1
    mov     w2, #0
.Lft_index:
    str     w2, [x5, w1, uxtw #2]
    ldr     w4, [x3, w1, uxtw #2]
    add     w2, w2, w4
    add     w1, w1, #1
    cmp     w1, #16
    b.ls    .Lft_index
    // раскладка символов в каноническом порядке
    adrp    x6, inf_lit_sym
    add     x6, x6, :lo12:inf_lit_sym
    mov     w1, #0
.Lft_place:
    ldrb    w2, [x0, w1, uxtw]
    ldr     w4, [x5, w2, uxtw #2]
    str     w1, [x6, w4, uxtw #2]
    add     w4, w4, #1
    str     w4, [x5, w2, uxtw #2]
    add     w1, w1, #1
    cmp     w1, #288
    b.lo    .Lft_place
    // расстояния: тридцать кодов по пять бит
    adrp    x3, inf_dist_counts
    add     x3, x3, :lo12:inf_dist_counts
    mov     x4, #4
.Lft_zero_dist:
    stp     xzr, xzr, [x3], #16
    subs    x4, x4, #1
    b.ne    .Lft_zero_dist
    adrp    x3, inf_dist_counts
    add     x3, x3, :lo12:inf_dist_counts
    mov     w4, #30
    str     w4, [x3, #20]            // inf_dist_counts[5] = 30
    adrp    x6, inf_dist_sym
    add     x6, x6, :lo12:inf_dist_sym
    mov     w1, #0
.Lft_dist:
    str     w1, [x6, w1, uxtw #2]
    add     w1, w1, #1
    cmp     w1, #30
    b.lo    .Lft_dist
    ret
inf_fixed_tables_end:

// inf_dyn_table: каноническая таблица из массива длин.
// x0 = счётчики (16 dword), x1 = символы (dword), x2 = длины (байты),
// w3 = число длин. Меняет x0-x17.
inf_dyn_table:
    mov     x9, x0
    mov     x4, #4
.Lidtb_zero:
    stp     xzr, xzr, [x9], #16      // 16 счётчиков парами
    subs    x4, x4, #1
    b.ne    .Lidtb_zero
    mov     w4, #0
.Lidtb_count:
    ldrb    w5, [x2, w4, uxtw]
    ldr     w6, [x0, w5, uxtw #2]
    add     w6, w6, #1
    str     w6, [x0, w5, uxtw #2]
    add     w4, w4, #1
    cmp     w4, w3
    b.lo    .Lidtb_count
    adrp    x7, inf_idx
    add     x7, x7, :lo12:inf_idx
    mov     w4, #1
    mov     w5, #0
.Lidtb_index:
    str     w5, [x7, w4, uxtw #2]
    ldr     w6, [x0, w4, uxtw #2]
    add     w5, w5, w6
    add     w4, w4, #1
    cmp     w4, #16
    b.ls    .Lidtb_index
    mov     w4, #0
.Lidtb_place:
    ldrb    w5, [x2, w4, uxtw]
    cbz     w5, .Lidtb_skip
    ldr     w6, [x7, w5, uxtw #2]
    str     w4, [x1, w6, uxtw #2]
    add     w6, w6, #1
    str     w6, [x7, w5, uxtw #2]
.Lidtb_skip:
    add     w4, w4, #1
    cmp     w4, w3
    b.lo    .Lidtb_place
    ret

// --- динамический блок (BTYPE=10) ---------------------------------------
// Заголовок по RFC 1951, раздел 3.2.7: HLIT, HDIST, HCLEN, алфавит кодов длин,
// затем длины литералов/расстояний. Коды ошибок: 8 — сломанный заголовок
// динамического блока, 5 — неверный код Хаффмана, 4 — вход исчерпан.
    .global inf_dynamic_tables
    .global inf_dynamic_tables_end
inf_dynamic_tables:
    stp     x29, x30, [sp, #-64]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]

    mov     w0, #5
    bl      get_bits
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    ldr     w10, [x9]
    cbnz    w10, .Lidt_done
    add     w19, w0, #257            // число литералов/длин
    cmp     w19, #286
    b.hi    .Lidt_hdr

    mov     w0, #5
    bl      get_bits
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    ldr     w10, [x9]
    cbnz    w10, .Lidt_done
    add     w20, w0, #1              // число расстояний
    cmp     w20, #30
    b.hi    .Lidt_hdr

    mov     w0, #4
    bl      get_bits
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    ldr     w10, [x9]
    cbnz    w10, .Lidt_done
    add     w10, w0, #4
    adrp    x9, inf_ncl
    add     x9, x9, :lo12:inf_ncl
    str     w10, [x9]

    // длины алфавита кодов длин: HCLEN+4 трёхбитных значений в порядке cl_order
    adrp    x9, inf_cl_lens
    add     x9, x9, :lo12:inf_cl_lens
    mov     x10, #19
.Lidt_cl_zero:
    strb    wzr, [x9], #1
    subs    x10, x10, #1
    b.ne    .Lidt_cl_zero
    mov     w21, #0
.Lidt_cl_read:
    adrp    x9, inf_ncl
    add     x9, x9, :lo12:inf_ncl
    ldr     w10, [x9]
    cmp     w21, w10
    b.hs    .Lidt_cl_build
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    ldr     w10, [x9]
    cbnz    w10, .Lidt_done
    mov     w0, #3
    bl      get_bits
    adrp    x9, inf_cl_order
    add     x9, x9, :lo12:inf_cl_order
    ldrb    w10, [x9, w21, uxtw]
    adrp    x9, inf_cl_lens
    add     x9, x9, :lo12:inf_cl_lens
    strb    w0, [x9, w10, uxtw]
    add     w21, w21, #1
    b       .Lidt_cl_read
.Lidt_cl_build:
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    ldr     w10, [x9]
    cbnz    w10, .Lidt_done
    adrp    x0, inf_cl_counts
    add     x0, x0, :lo12:inf_cl_counts
    adrp    x1, inf_cl_sym
    add     x1, x1, :lo12:inf_cl_sym
    adrp    x2, inf_cl_lens
    add     x2, x2, :lo12:inf_cl_lens
    mov     w3, #19
    bl      inf_dyn_table

    // длины литералов и расстояний: HLIT + HDIST значений
    add     w21, w19, w20
    mov     w22, #0
.Lidt_len_loop:
    cmp     w22, w21
    b.hs    .Lidt_lens_done
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    ldr     w10, [x9]
    cbnz    w10, .Lidt_done
    adrp    x0, inf_cl_counts
    add     x0, x0, :lo12:inf_cl_counts
    adrp    x1, inf_cl_sym
    add     x1, x1, :lo12:inf_cl_sym
    bl      huff_decode
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    ldr     w10, [x9]
    cbnz    w10, .Lidt_done
    cmp     w0, #15
    b.hi    .Lidt_repeat
    adrp    x9, inf_dyn_lens
    add     x9, x9, :lo12:inf_dyn_lens
    strb    w0, [x9, w22, uxtw]
    add     w22, w22, #1
    b       .Lidt_len_loop
.Lidt_repeat:
    cmp     w0, #16
    b.eq    .Lidt_rep16
    cmp     w0, #17
    b.eq    .Lidt_rep17
    mov     w0, #7                   // 18: нули, 11..138 раз
    bl      get_bits
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    ldr     w10, [x9]
    cbnz    w10, .Lidt_done
    add     w10, w0, #11
    b       .Lidt_fill_zero
.Lidt_rep17:
    mov     w0, #3                   // 17: нули, 3..10 раз
    bl      get_bits
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    ldr     w10, [x9]
    cbnz    w10, .Lidt_done
    add     w10, w0, #3
.Lidt_fill_zero:
    mov     w11, w22
    add     w11, w11, w10
    cmp     w11, w21
    b.hi    .Lidt_hdr
.Lidt_zero_loop:
    cbz     w10, .Lidt_len_loop
    adrp    x9, inf_dyn_lens
    add     x9, x9, :lo12:inf_dyn_lens
    strb    wzr, [x9, w22, uxtw]
    add     w22, w22, #1
    sub     w10, w10, #1
    b       .Lidt_zero_loop
.Lidt_rep16:
    cbz     w22, .Lidt_hdr
    adrp    x9, inf_dyn_lens
    add     x9, x9, :lo12:inf_dyn_lens
    sub     w10, w22, #1
    ldrb    w10, [x9, w10, uxtw]     // предыдущая длина
    str     x10, [sp, #48]
    mov     w0, #2
    bl      get_bits
    ldr     x10, [sp, #48]
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    ldr     w11, [x9]
    cbnz    w11, .Lidt_done
    add     w12, w0, #3              // повтор предыдущей длины 3..6 раз
    mov     w11, w22
    add     w11, w11, w12
    cmp     w11, w21
    b.hi    .Lidt_hdr
.Lidt_rep_loop:
    cbz     w12, .Lidt_len_loop
    adrp    x9, inf_dyn_lens
    add     x9, x9, :lo12:inf_dyn_lens
    strb    w10, [x9, w22, uxtw]
    add     w22, w22, #1
    sub     w12, w12, #1
    b       .Lidt_rep_loop
.Lidt_lens_done:
    adrp    x0, inf_lit_counts
    add     x0, x0, :lo12:inf_lit_counts
    adrp    x1, inf_lit_sym
    add     x1, x1, :lo12:inf_lit_sym
    adrp    x2, inf_dyn_lens
    add     x2, x2, :lo12:inf_dyn_lens
    mov     w3, w19
    bl      inf_dyn_table
    adrp    x0, inf_dist_counts
    add     x0, x0, :lo12:inf_dist_counts
    adrp    x1, inf_dist_sym
    add     x1, x1, :lo12:inf_dist_sym
    adrp    x2, inf_dyn_lens
    add     x2, x2, :lo12:inf_dyn_lens
    add     x2, x2, x19
    mov     w3, w20
    bl      inf_dyn_table
    b       .Lidt_done
.Lidt_hdr:
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    mov     w10, #8
    str     w10, [x9]
.Lidt_done:
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #64
    ret
inf_dynamic_tables_end:

// --- блок «как есть» (BTYPE=00) ----------------------------------------
// Выравнивание к границе байта, LEN, NLEN, LEN байт данных. После выравнивания
// inf_cnt кратен 8, а два поля по 16 бит добираются до нуля, поэтому первый
// байт блока лежит ровно по inf_in. Целый блок копируется куском, предел
// вывода проверяется ДО копии — весь блок обязан влезть целиком. Обрезанный
// блок идёт по прежнему побайтовому пути: он один в один повторяет поведение
// x86-64 (дописывает ОДИН нулевой байт за концом входа и ставит inf_err = 4).
// Меняет x0-x12.
    .global inf_stored
    .global inf_stored_end
inf_stored:
    stp     x29, x30, [sp, #-32]!
    str     x20, [sp, #16]           // x20 — адрес быстрой таблицы вызывающего
    adrp    x9, inf_cnt
    add     x9, x9, :lo12:inf_cnt
    ldr     x10, [x9]
    and     x10, x10, #7
    adrp    x11, inf_acc
    add     x11, x11, :lo12:inf_acc
    ldr     x12, [x11]
    lsr     x12, x12, x10
    str     x12, [x11]
    ldr     x12, [x9]
    sub     x12, x12, x10
    str     x12, [x9]
    mov     w0, #16
    bl      get_bits
    mov     w20, w0                  // LEN (get_bits не трогает x20)
    mov     w0, #16
    bl      get_bits
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    ldr     w10, [x9]
    cbnz    w10, .Lis_done
    mov     w11, #0xFFFF
    eor     w11, w0, w11             // NLEN — инверсия в пределах 16 бит
    cmp     w20, w11
    b.ne    .Lis_nlen
    adrp    x9, inf_out
    add     x9, x9, :lo12:inf_out
    ldr     x10, [x9]                // приёмник
    add     x11, x10, x20            // конец блока
    adrp    x12, inf_out_end
    add     x12, x12, :lo12:inf_out_end
    ldr     x12, [x12]
    cmp     x11, x12
    b.hi    .Lis_full
    adrp    x11, inf_in
    add     x11, x11, :lo12:inf_in
    ldr     x12, [x11]               // сколько байт блока есть во входе
    adrp    x13, inf_in_end
    add     x13, x13, :lo12:inf_in_end
    ldr     x13, [x13]
    sub     x13, x13, x12
    cmp     x13, x20
    b.lo    .Lis_copy                // во входе меньше, чем LEN: блок обрезан
    cbz     w20, .Lis_done           // пустой блок: копировать нечего
    adrp    x9, inf_cnt
    add     x9, x9, :lo12:inf_cnt
    ldr     x13, [x9]
    cbnz    x13, .Lis_copy           // биты выше байта: страховка инварианта
    adrp    x9, inf_acc
    add     x9, x9, :lo12:inf_acc
    ldr     x13, [x9]
    cbnz    x13, .Lis_copy
    // копия блока: x12 = источник, x10 = приёмник, w20 = сколько
    mov     w14, #0
.Lis_bulk:
    cmp     w14, w20
    b.hs    .Lis_bulk_done
    ldrb    w15, [x12, w14, uxtw]
    strb    w15, [x10, w14, uxtw]
    add     w14, w14, #1
    b       .Lis_bulk
.Lis_bulk_done:
    adrp    x9, inf_in
    add     x9, x9, :lo12:inf_in
    ldr     x13, [x9]
    add     x13, x13, x20
    str     x13, [x9]
    adrp    x9, inf_out
    add     x9, x9, :lo12:inf_out
    ldr     x13, [x9]
    add     x13, x13, x20
    str     x13, [x9]
.Lis_done:
    ldr     x20, [sp, #16]
    ldp     x29, x30, [sp], #32
    ret
.Lis_nlen:
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    mov     w10, #3
    str     w10, [x9]
    b       .Lis_done
.Lis_full:
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    mov     w10, #9                  // вывод не влез в предел inflate_lim
    str     w10, [x9]
    b       .Lis_done
.Lis_copy:
    cbz     w20, .Lis_done
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    ldr     w10, [x9]
    cbnz    w10, .Lis_done
    mov     w0, #8
    bl      get_bits
    adrp    x9, inf_out
    add     x9, x9, :lo12:inf_out
    ldr     x10, [x9]
    strb    w0, [x10]
    add     x10, x10, #1
    str     x10, [x9]
    sub     w20, w20, #1
    b       .Lis_copy
inf_stored_end:

// --- копирование совпадения --------------------------------------------
// inf_copy_match: w0 = длина, w1 = расстояние. Конец совпадения не должен
// выйти за предел (иначе inf_err = 9), начало источника — не раньше начала
// вывода (иначе inf_err = 6). Копия побайтовая, поэтому перекрытие работает
// само (в x86-64 ядре расстояние >= 8 копируется по 8 байт).
// Меняет x0-x12.
    .global inf_copy_match
    .global inf_copy_match_end
inf_copy_match:
    mov     w0, w0                   // аргументы — 32-битные
    mov     w1, w1
    adrp    x9, inf_out
    add     x9, x9, :lo12:inf_out
    ldr     x10, [x9]                // приёмник
    add     x11, x10, x0             // конец совпадения
    adrp    x12, inf_out_end
    add     x12, x12, :lo12:inf_out_end
    ldr     x12, [x12]
    cmp     x11, x12
    b.hi    .Lcm_full
    sub     x11, x10, x1             // источник
    adrp    x12, inf_out_start
    add     x12, x12, :lo12:inf_out_start
    ldr     x12, [x12]
    cmp     x11, x12
    b.lo    .Lcm_far
    mov     w2, #0
.Lcm_loop:
    cmp     w2, w0
    b.hs    .Lcm_done
    ldrb    w3, [x11, w2, uxtw]
    strb    w3, [x10, w2, uxtw]
    add     w2, w2, #1
    b       .Lcm_loop
.Lcm_done:
    add     x10, x10, x0
    str     x10, [x9]
    ret
.Lcm_far:
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    mov     w10, #6
    str     w10, [x9]
    ret
.Lcm_full:
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    mov     w10, #9
    str     w10, [x9]
    ret
inf_copy_match_end:

// --- разжатие целиком ---------------------------------------------------
// inflate_lim: x0 = поток, x1 = длина, x2 = буфер, w3 = вместимость.
// inflate:     x0 = поток, x1 = длина, x2 = буфер (предела нет).
// Тело общее (метка inflate_body) — различается только inf_out_end.
    .global inflate_lim
    .global inflate_lim_end
inflate_lim:
    sub     sp, sp, #192
    stp     x29, x30, [sp, #16]
    stp     x19, x20, [sp, #32]
    stp     x21, x22, [sp, #48]
    stp     x23, x24, [sp, #64]
    stp     x25, x26, [sp, #80]
    stp     x27, x28, [sp, #96]
    mov     w9, w3
    add     x9, x2, x9               // первый байт за буфером
    adrp    x10, inf_out_end
    add     x10, x10, :lo12:inf_out_end
    str     x9, [x10]
    b       inflate_body
inflate_lim_end:

    .global inflate
    .global inflate_end
inflate:
    sub     sp, sp, #192
    stp     x29, x30, [sp, #16]
    stp     x19, x20, [sp, #32]
    stp     x21, x22, [sp, #48]
    stp     x23, x24, [sp, #64]
    stp     x25, x26, [sp, #80]
    stp     x27, x28, [sp, #96]
    adrp    x9, inf_out_end
    add     x9, x9, :lo12:inf_out_end
    mov     x10, #-1                 // предела нет
    str     x10, [x9]
inflate_body:
    adrp    x9, inf_in
    add     x9, x9, :lo12:inf_in
    str     x0, [x9]
    add     x10, x0, x1
    adrp    x9, inf_in_end
    add     x9, x9, :lo12:inf_in_end
    str     x10, [x9]
    adrp    x9, inf_acc
    add     x9, x9, :lo12:inf_acc
    str     xzr, [x9]
    adrp    x9, inf_cnt
    add     x9, x9, :lo12:inf_cnt
    str     xzr, [x9]
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    str     wzr, [x9]
    adrp    x9, inf_out
    add     x9, x9, :lo12:inf_out
    str     x2, [x9]
    adrp    x9, inf_out_start
    add     x9, x9, :lo12:inf_out_start
    str     x2, [x9]
    mov     x19, x2                  // начало вывода
    cmp     x1, #2
    b.lo    .Lif_hdr_err
    ldrb    w10, [x0]                // CMF
    ldrb    w11, [x0, #1]            // FLG
    and     w12, w10, #0xF
    cmp     w12, #8
    b.ne    .Lif_hdr_err
    lsr     w12, w10, #4
    cmp     w12, #7
    b.hi    .Lif_hdr_err
    tst     w11, #0x20               // FDICT не поддерживается
    b.ne    .Lif_hdr_err
    lsl     w10, w10, #8
    orr     w10, w10, w11
    mov     w11, #31
    udiv    w12, w10, w11
    msub    w10, w12, w11, w10       // остаток по модулю 31
    cbnz    w10, .Lif_hdr_err
    adrp    x9, inf_in
    add     x9, x9, :lo12:inf_in
    ldr     x10, [x9]
    add     x10, x10, #2
    str     x10, [x9]
.Lif_block:
    mov     w0, #1
    bl      get_bits
    adrp    x9, inf_final
    add     x9, x9, :lo12:inf_final
    str     w0, [x9]
    mov     w0, #2
    bl      get_bits
    cbz     w0, .Lif_stored
    cmp     w0, #1
    b.eq    .Lif_fixed
    cmp     w0, #2
    b.eq    .Lif_dyn
    b       .Lif_btype3
.Lif_stored:
    bl      inf_stored
    b       .Lif_next
.Lif_fixed:
    bl      inf_fixed_tables
    b       .Lif_tables
.Lif_dyn:
    bl      inf_dynamic_tables
.Lif_tables:
    // остатка вывода меньше 64 байт: быстрые таблицы не окупаются (обнуление и
    // раскладка 512 записей дороже, чем разбор десятка символов точным путём)
    adrp    x9, inf_out_end
    add     x9, x9, :lo12:inf_out_end
    ldr     x10, [x9]
    sub     x10, x10, x19
    adrp    x9, inf_out
    add     x9, x9, :lo12:inf_out
    ldr     x11, [x9]
    sub     x10, x10, x11
    cmp     x10, #64
    b.hs    .Lif_build_tables
    adrp    x9, inf_fast_ok
    add     x9, x9, :lo12:inf_fast_ok
    str     wzr, [x9]
    b       .Lif_tables_ready
.Lif_build_tables:
    // быстрые таблицы по тем же счётчикам и символам, что собрали построители
    adrp    x0, inf_lit_counts
    add     x0, x0, :lo12:inf_lit_counts
    adrp    x1, inf_lit_sym
    add     x1, x1, :lo12:inf_lit_sym
    adrp    x2, inf_fast_lit
    add     x2, x2, :lo12:inf_fast_lit
    bl      inf_fast_build
    adrp    x0, inf_dist_counts
    add     x0, x0, :lo12:inf_dist_counts
    adrp    x1, inf_dist_sym
    add     x1, x1, :lo12:inf_dist_sym
    adrp    x2, inf_fast_dist
    add     x2, x2, :lo12:inf_fast_dist
    bl      inf_fast_build
    // Всё, что нужно горячему циклу, — в регистрах или в кадре: адреса
    // медленного пути и таблиц добавок лежат в кадре со смещениями 128..184.
    adrp    x9, inf_lit_sym
    add     x9, x9, :lo12:inf_lit_sym
    str     x9, [sp, #128]           // символы литералов (медленный путь)
    adrp    x9, inf_lit_counts
    add     x9, x9, :lo12:inf_lit_counts
    str     x9, [sp, #136]           // счётчики длин литералов
    adrp    x9, inf_dist_sym
    add     x9, x9, :lo12:inf_dist_sym
    str     x9, [sp, #144]
    adrp    x9, inf_dist_counts
    add     x9, x9, :lo12:inf_dist_counts
    str     x9, [sp, #152]
    adrp    x9, len_extra
    add     x9, x9, :lo12:len_extra
    str     x9, [sp, #160]
    adrp    x9, len_base
    add     x9, x9, :lo12:len_base
    str     x9, [sp, #168]
    adrp    x9, dist_base
    add     x9, x9, :lo12:dist_base
    str     x9, [sp, #176]
    adrp    x9, dist_extra
    add     x9, x9, :lo12:dist_extra
    str     x9, [sp, #184]
    adrp    x9, inf_fast_ok
    add     x9, x9, :lo12:inf_fast_ok
    mov     w10, #1
    str     w10, [x9]
.Lif_tables_ready:
    adrp    x20, inf_fast_lit
    add     x20, x20, :lo12:inf_fast_lit
    adrp    x27, inf_fast_dist
    add     x27, x27, :lo12:inf_fast_dist
    adrp    x9, inf_out_end
    add     x9, x9, :lo12:inf_out_end
    ldr     x26, [x9]                // предел вывода

// --- горячий цикл: всё состояние в регистрах ---
//   x19 = начало вывода, x20 = быстрая таблица литералов и длин,
//   x21 = аккумулятор бит, x22 = сколько в нём бит, x23 = указатель вывода,
//   x24 = указатель входа, x25 = конец входа, x26 = предел вывода,
//   x27 = быстрая таблица расстояний, w28 = символ.
//   Совпадение разбирается здесь же (добавочные биты длины, код расстояния,
//   добавочные биты расстояния, копирование с перекрытием) — без bl и без
//   похода в .bss. Предел вывода цикл проверяет сам и потому работает и при
//   вместимости впритык: литерал — до записи, конец совпадения — перед
//   копированием. Как только быстрый цикл не может гарантировать себе вход
//   или короткий код, он уходит на точный путь .Lif_sym_slow — там прежний
//   код, и он даёт те же коды ошибок и те же байты, что раньше.
//   Инвариант входа: при входе в .Lif_decode в x22 не меньше 32 бит, а во
//   входе не меньше восьми байт — поэтому дозаправка четырьмя байтами
//   (в начале символа и в середине совпадения) безопасна.
.Lif_sym:
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    ldr     w10, [x9]
    cbnz    w10, .Lif_bad
    adrp    x9, inf_fast_ok
    add     x9, x9, :lo12:inf_fast_ok
    ldr     w10, [x9]
    cbz     w10, .Lif_sym_slow     // таблицы не строились: точный путь
    adrp    x9, inf_acc
    add     x9, x9, :lo12:inf_acc
    ldr     x21, [x9]
    adrp    x9, inf_cnt
    add     x9, x9, :lo12:inf_cnt
    ldr     x22, [x9]
    adrp    x9, inf_out
    add     x9, x9, :lo12:inf_out
    ldr     x23, [x9]
    adrp    x9, inf_in
    add     x9, x9, :lo12:inf_in
    ldr     x24, [x9]
    adrp    x9, inf_in_end
    add     x9, x9, :lo12:inf_in_end
    ldr     x25, [x9]
.Lif_loop:
    cmp     x23, x26                 // под литерал место ещё есть?
    b.hs    .Lif_sym_slow
    cmp     x22, #32                 // бит хватает на символ и добавки?
    b.hs    .Lif_decode
    sub     x9, x25, x24             // байт во входе
    cmp     x9, #8
    b.lo    .Lif_sym_slow
    ldr     w10, [x24], #4
    lsl     x10, x10, x22
    orr     x21, x21, x10
    add     x22, x22, #32
.Lif_decode:
    and     x9, x21, #0x1FF
    ldr     w10, [x20, x9, lsl #2]   // запись таблицы литералов и длин
    ubfx    w11, w10, #16, #8        // длина кода
    cbz     w11, .Lif_sym_slow       // код длиннее девяти бит
    lsr     x21, x21, x11            // код израсходован
    sub     x22, x22, x11
    uxth    w28, w10                 // символ — младшие 16 бит записи
    cmp     w28, #256
    b.hs    .Lif_wide
    strb    w28, [x23], #1           // литерал: место гарантировано
    b       .Lif_loop
.Lif_wide:
    b.eq    .Lif_end_block           // 256 — конец блока
    cmp     w28, #286
    b.hs    .Lif_fast_bad            // 286/287 литералом быть не могут
    b       .Lif_fast_match          // 257..285 — длина совпадения
.Lif_end_block:
    // конец блока: состояние в .bss, дальше прежний код
    adrp    x9, inf_acc
    add     x9, x9, :lo12:inf_acc
    str     x21, [x9]
    adrp    x9, inf_cnt
    add     x9, x9, :lo12:inf_cnt
    str     x22, [x9]
    adrp    x9, inf_out
    add     x9, x9, :lo12:inf_out
    str     x23, [x9]
    adrp    x9, inf_in
    add     x9, x9, :lo12:inf_in
    str     x24, [x9]
    b       .Lif_next

// --- совпадение целиком в горячем цикле ---
// w28 = 257..285; x16 = длина, x13 = расстояние, x14 = источник.
// Области чтения и записи не выходят за [inf_out_start, inf_out_end):
// совпадение не длиннее 258 байт, а цикл пишет только ниже x26.
// Расстояние дальше начала вывода — та же ошибка 6, что у inf_copy_match.
.Lif_fast_match:
    sub     w9, w28, #257
    ldr     x12, [sp, #160]          // добавочные биты длины
    ldr     x13, [sp, #168]          // база длины
    ldrb    w11, [x12, w9, uxtw]
    ldrh    w12, [x13, w9, uxtw #1]
    mov     x13, x21
    lsr     x21, x21, x11
    sub     x22, x22, x11
    lsl     x14, x21, x11
    sub     x13, x13, x14            // добавочные биты
    add     x16, x12, x13            // длина совпадения
    cmp     x22, #28                 // хватает на код расстояния и добавку?
    b.hs    .Lif_fast_dist
    ldr     w10, [x24], #4           // ещё четыре байта: их гарантирует цикл
    lsl     x10, x10, x22
    orr     x21, x21, x10
    add     x22, x22, #32
.Lif_fast_dist:
    and     x9, x21, #0x1FF
    ldr     w10, [x27, x9, lsl #2]   // запись таблицы расстояний
    ubfx    w11, w10, #16, #8
    cbz     w11, .Lif_dc_scan        // код расстояния длиннее девяти бит
    lsr     x21, x21, x11
    sub     x22, x22, x11
    uxth    w17, w10                 // символ расстояния
.Lif_fast_dist_base:
    ldr     x12, [sp, #176]          // база расстояния
    ldr     x13, [sp, #184]          // добавочные биты расстояния
    ldr     w10, [x12, w17, uxtw #2]
    ldrb    w11, [x13, w17, uxtw]
    mov     x13, x21
    lsr     x21, x21, x11
    sub     x22, x22, x11
    lsl     x14, x21, x11
    sub     x13, x13, x14
    add     x13, x10, x13            // расстояние
    add     x9, x23, x16             // совпадение целиком влезает в буфер?
    cmp     x9, x26
    b.hi    .Lif_fast_full
    sub     x14, x23, x13            // источник
    cmp     x14, x19
    b.lo    .Lif_fast_far
    // --- копирование совпадения: 16, 8, затем 4/2/1 байта ---
    // Перекрытие допустимо только при расстоянии не меньше шага копии: тогда
    // каждый блок читается из уже записанного раньше (в x86-64 ядре совпадение
    // при расстоянии >= 8 копируется по 8 байт — семантика та же).
    cmp     x13, #8
    b.lo    .Lif_cp_bytes
    cmp     x16, #8
    b.lo    .Lif_cp_tail
    cmp     x13, #16
    b.lo    .Lif_cp8
    b       .Lif_cp16
.Lif_cp16:
    cmp     x16, #16
    b.lo    .Lif_cp8
    ldp     x9, x10, [x14], #16
    stp     x9, x10, [x23], #16
    sub     x16, x16, #16
    b       .Lif_cp16
.Lif_cp8:
    cmp     x16, #8
    b.lo    .Lif_cp_tail
    ldr     x9, [x14], #8
    str     x9, [x23], #8
    sub     x16, x16, #8
    b       .Lif_cp8
.Lif_cp_tail:                        // 0..7 байт, расстояние не меньше 8
    cbz     x16, .Lif_loop
    tbz     x16, #2, .Lif_cp_t2
    ldr     w9, [x14], #4
    str     w9, [x23], #4
.Lif_cp_t2:
    tbz     x16, #1, .Lif_cp_t1
    ldrh    w9, [x14], #2
    strh    w9, [x23], #2
.Lif_cp_t1:
    tbz     x16, #0, .Lif_loop
    ldrb    w9, [x14], #1
    strb    w9, [x23], #1
    b       .Lif_loop
.Lif_cp_bytes:                       // расстояние меньше 8: побайтово
    cbz     x16, .Lif_loop
.Lif_cp_b1:
    ldrb    w9, [x14], #1
    strb    w9, [x23], #1
    subs    x16, x16, #1
    b.ne    .Lif_cp_b1
    b       .Lif_loop
.Lif_dc_scan:
    // Код расстояния длиннее девяти бит: разбор по счётчикам длин, как в
    // huff_decode, но биты берутся из регистров (в них не меньше 28 бит, а
    // вход не может кончиться — за этим следит цикл). Код не нашёлся за
    // 15 длин — та же ошибка 5, что у huff_decode. x16 (длина совпадения)
    // здесь не трогается: он нужен копированию.
    ldr     x15, [sp, #152]          // счётчики длин расстояний
    ldr     x12, [sp, #144]          // символы расстояний
    mov     w10, #0                  // код
    mov     w11, #0                  // первый код этой длины
    mov     w13, #0                  // индекс в символах
    mov     x14, #1                  // длина кода
.Lif_dc_loop:
    and     x9, x21, #1
    lsr     x21, x21, #1
    sub     x22, x22, #1
    lsl     w10, w10, #1
    orr     w10, w10, w9
    ldr     w9, [x15, x14, lsl #2]
    sub     w17, w10, w11
    cmp     w17, w9
    b.lo    .Lif_dc_found
    add     w13, w13, w9
    add     w11, w11, w9
    lsl     w11, w11, #1
    add     x14, x14, #1
    cmp     x14, #15
    b.ls    .Lif_dc_loop
    adrp    x9, inf_acc              // символа нет: inf_err = 5
    add     x9, x9, :lo12:inf_acc
    str     x21, [x9]
    adrp    x9, inf_cnt
    add     x9, x9, :lo12:inf_cnt
    str     x22, [x9]
    adrp    x9, inf_out
    add     x9, x9, :lo12:inf_out
    str     x23, [x9]
    adrp    x9, inf_in
    add     x9, x9, :lo12:inf_in
    str     x24, [x9]
    b       .Lif_lit_bad
.Lif_dc_found:
    add     w13, w13, w17
    ldr     w17, [x12, w13, uxtw #2] // символ расстояния
    b       .Lif_fast_dist_base
.Lif_fast_bad:
    adrp    x9, inf_acc
    add     x9, x9, :lo12:inf_acc
    str     x21, [x9]
    adrp    x9, inf_cnt
    add     x9, x9, :lo12:inf_cnt
    str     x22, [x9]
    adrp    x9, inf_out
    add     x9, x9, :lo12:inf_out
    str     x23, [x9]
    adrp    x9, inf_in
    add     x9, x9, :lo12:inf_in
    str     x24, [x9]
    b       .Lif_lit_bad
.Lif_fast_full:
    // совпадение не влезает: предел проверен ДО записи, код 9 и возврат -2 —
    // как у inf_copy_match (.Lcm_full)
    adrp    x9, inf_acc
    add     x9, x9, :lo12:inf_acc
    str     x21, [x9]
    adrp    x9, inf_cnt
    add     x9, x9, :lo12:inf_cnt
    str     x22, [x9]
    adrp    x9, inf_out
    add     x9, x9, :lo12:inf_out
    str     x23, [x9]
    adrp    x9, inf_in
    add     x9, x9, :lo12:inf_in
    str     x24, [x9]
    b       .Lif_full
.Lif_fast_far:
    adrp    x9, inf_acc
    add     x9, x9, :lo12:inf_acc
    str     x21, [x9]
    adrp    x9, inf_cnt
    add     x9, x9, :lo12:inf_cnt
    str     x22, [x9]
    adrp    x9, inf_out
    add     x9, x9, :lo12:inf_out
    str     x23, [x9]
    adrp    x9, inf_in
    add     x9, x9, :lo12:inf_in
    str     x24, [x9]
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    mov     w10, #6
    str     w10, [x9]
    b       .Lif_bad

.Lif_match:
    sub     w10, w28, #257           // индекс символа длины
    adrp    x9, len_extra
    add     x9, x9, :lo12:len_extra
    ldrb    w0, [x9, w10, uxtw]
    bl      get_bits
    adrp    x9, len_base
    add     x9, x9, :lo12:len_base
    ldrh    w11, [x9, w10, uxtw #1]
    add     w0, w0, w11
    adrp    x9, fx_len
    add     x9, x9, :lo12:fx_len
    str     w0, [x9]
    adrp    x0, inf_fast_dist
    add     x0, x0, :lo12:inf_fast_dist
    adrp    x1, inf_dist_sym
    add     x1, x1, :lo12:inf_dist_sym
    adrp    x2, inf_dist_counts
    add     x2, x2, :lo12:inf_dist_counts
    bl      inf_fast_decode
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    ldr     w11, [x9]
    cbnz    w11, .Lif_bad
    adrp    x9, dist_base
    add     x9, x9, :lo12:dist_base
    ldr     w10, [x9, w0, uxtw #2]
    adrp    x9, dist_extra
    add     x9, x9, :lo12:dist_extra
    ldrb    w11, [x9, w0, uxtw]
    mov     w0, w11
    bl      get_bits
    add     w1, w0, w10              // расстояние
    adrp    x9, fx_len
    add     x9, x9, :lo12:fx_len
    ldr     w0, [x9]
    bl      inf_copy_match
    b       .Lif_sym
.Lif_sym_slow:
    // точный путь inf_fast_decode: впритык к пределу вывода, меньше восьми
    // байт во входе, код длиннее девяти бит или откат из быстрого совпадения.
    // Состояние из регистров возвращается в .bss — его читают get_bits,
    // inf_fast_decode, huff_decode и обёртки capi.
    adrp    x9, inf_acc
    add     x9, x9, :lo12:inf_acc
    str     x21, [x9]
    adrp    x9, inf_cnt
    add     x9, x9, :lo12:inf_cnt
    str     x22, [x9]
    adrp    x9, inf_out
    add     x9, x9, :lo12:inf_out
    str     x23, [x9]
    adrp    x9, inf_in
    add     x9, x9, :lo12:inf_in
    str     x24, [x9]
    mov     x0, x20
    ldr     x1, [sp, #128]
    ldr     x2, [sp, #136]
    bl      inf_fast_decode
    cmp     w0, #-1                  // ошибка: код уже в inf_err
    b.eq    .Lif_bad
    cmp     w0, #256
    b.eq    .Lif_next
    b.lo    .Lif_lit
    cmp     w0, #286
    b.hs    .Lif_lit_bad
    mov     w28, w0
    b       .Lif_match
.Lif_full:
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    mov     w10, #9
    str     w10, [x9]
    b       .Lif_bad
.Lif_lit:
    adrp    x9, inf_out
    add     x9, x9, :lo12:inf_out
    ldr     x10, [x9]
    adrp    x11, inf_out_end
    add     x11, x11, :lo12:inf_out_end
    ldr     x11, [x11]
    cmp     x10, x11                 // литерал пишется только ниже предела
    b.hs    .Lif_full
    strb    w0, [x10]
    add     x10, x10, #1
    str     x10, [x9]
    b       .Lif_sym
.Lif_lit_bad:
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    mov     w10, #5
    str     w10, [x9]
    b       .Lif_bad
.Lif_btype3:
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    mov     w10, #2
    str     w10, [x9]
    b       .Lif_bad
.Lif_next:
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    ldr     w10, [x9]
    cbnz    w10, .Lif_bad
    adrp    x9, inf_final
    add     x9, x9, :lo12:inf_final
    ldr     w10, [x9]
    cbz     w10, .Lif_block
    // выравнивание к байту и трейлер Adler-32, старшим байтом вперёд
    adrp    x9, inf_cnt
    add     x9, x9, :lo12:inf_cnt
    ldr     x10, [x9]
    and     x10, x10, #7
    adrp    x11, inf_acc
    add     x11, x11, :lo12:inf_acc
    ldr     x12, [x11]
    lsr     x12, x12, x10
    str     x12, [x11]
    ldr     x12, [x9]
    sub     x12, x12, x10
    str     x12, [x9]
    adrp    x9, inf_out
    add     x9, x9, :lo12:inf_out
    ldr     x11, [x9]
    sub     x12, x11, x19
    mov     w0, #1
    mov     x1, x19
    mov     x2, #0
    mov     x3, x12
    bl      adler32_update
    str     x0, [sp, #112]           // adler через get_bits
    mov     w10, #0                  // прочитанный трейлер
    mov     w11, #4
.Lif_adler:
    mov     w0, #8
    bl      get_bits
    lsl     w10, w10, #8
    orr     w10, w10, w0
    sub     w11, w11, #1
    cbnz    w11, .Lif_adler
    ldr     x0, [sp, #112]
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    ldr     w12, [x9]
    cbnz    w12, .Lif_bad
    cmp     w0, w10
    b.ne    .Lif_adler_bad
    adrp    x9, inf_out
    add     x9, x9, :lo12:inf_out
    ldr     x0, [x9]
    sub     x0, x0, x19              // число записанных байт
    adrp    x9, inf_in
    add     x9, x9, :lo12:inf_in
    ldr     x9, [x9]                 // как перечитано дозаправкой цикла
    adrp    x12, inf_cnt
    add     x12, x12, :lo12:inf_cnt
    ldr     x11, [x12]               // остаток в аккумуляторе
    and     x13, x11, #7             // недобранные биты
    sub     x11, x11, x13
    lsr     x11, x11, #3             // целые байты, перечитанные вперёд
    sub     x9, x9, x11              // первый байт за zlib-потоком
    adrp    x14, inf_in
    add     x14, x14, :lo12:inf_in
    str     x9, [x14]
    str     x13, [x12]               // остаток — только недобранные биты
    ldp     x27, x28, [sp, #96]
    ldp     x25, x26, [sp, #80]
    ldp     x23, x24, [sp, #64]
    ldp     x21, x22, [sp, #48]
    ldp     x19, x20, [sp, #32]
    ldp     x29, x30, [sp, #16]
    add     sp, sp, #192
    ret
.Lif_adler_bad:
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    mov     w10, #7
    str     w10, [x9]
.Lif_bad:
    mov     x0, #-1
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    ldr     w10, [x9]
    cmp     w10, #9                  // 9 — вывод не влез в предел inflate_lim
    b.ne    .Lif_bad_ret
    mov     x0, #-2
.Lif_bad_ret:
    ldp     x27, x28, [sp, #96]
    ldp     x25, x26, [sp, #80]
    ldp     x23, x24, [sp, #64]
    ldp     x21, x22, [sp, #48]
    ldp     x19, x20, [sp, #32]
    ldp     x29, x30, [sp, #16]
    add     sp, sp, #192
    ret
.Lif_hdr_err:
    adrp    x9, inf_err
    add     x9, x9, :lo12:inf_err
    mov     w10, #1
    str     w10, [x9]
    b       .Lif_bad
inflate_end:

    .section .note.GNU-stack,"",%progbits
