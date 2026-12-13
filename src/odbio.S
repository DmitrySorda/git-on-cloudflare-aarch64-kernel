// Хранилище объектов поверх драйвера ввода-вывода: открытие индекса, чтение
// и запись объекта по SHA, SHA-1 объекта git.
//
// Порт x86-64 ядра (src/odbio.asm основного проекта), символы 1:1, контракты
// те же, регистры другие. Слой работает только с буферами и callback'ами
// вызывающего: системных вызовов и файлов здесь нет, состояния в .bss нет.
//
//   odb_open:   x0 = запрос {0: objects.idx, 8: длина}. x0 = число корректных
//               строк индекса (формат строки — odb_idx_parse_line); -1 —
//               встретилась неверная строка.
//   odb_get:    x0 = запрос {0: objects.idx, 8: длина idx, 16: 40 hex,
//               24: callback чтения, 32: контекст, 40: буфер, 48: вместимость}.
//               callback: x0 = контекст, x1 = смещение в objects.bin,
//               x2 = буфер, x3 = длина -> x0 = прочитано байт (отрицательное —
//               отказ). x0 = длина тела, тело — в буфере; -1 — неверный
//               индекс; -4 — объекта нет; 0 — тело пустое (длина 0);
//               -2 — отказ callback или дочитано не столько, сколько просили;
//               -3 — вместимость меньше размера (тогда callback не
//               вызывается вовсе).
//   odb_put:    x0 = запрос {0: тип 1..4, 8: тело, 16: длина тела,
//               24: callback дописать в bin, 32: контекст, 40: callback
//               дописать строку в idx, 48: буфер строки (её заполняет
//               odb_put), 56: адрес текущей длины bin (u64) или 0 — тогда
//               смещение возвращает callback bin}.
//               callback bin: x0 = контекст, x1 = данные, x2 = длина ->
//               x0 = смещение записанного (отрицательное — отказ);
//               callback idx: x0 = контекст, x1 = строка, x2 = длина ->
//               x0 = 0 успех, отрицательное — отказ.
//               x0 = 1 — записано; -1 — неверный тип или нулевой запрос;
//               -2 — отказ callback. Порядок: сначала тело, потом строка
//               индекса (строка без тела опаснее, чем тело без строки).
//   object_sha: x0 = запрос {0: тип, 8: тело, 16: длина, 24: буфер 20}.
//               x0 = 1 — SHA-1 объекта git (sha1 от «<тип> <размер>\0» и
//               тела); 0 — неверный тип.
//
// Строка индекса — «sha40 тип смещение размер\n», как у make_store.py. Её
// длина 45 + цифры(смещение) + цифры(размер) байт. Смещение и размер пишутся
// как u64; размер тела в заголовке SHA-1 — через obj_header_encode, у
// которого размер 32-битный. Если задан адрес текущей длины bin, смещение
// берётся оттуда и после удачной записи тела увеличивается на его длину;
// callback bin обязан вернуть то же смещение — иначе строка индекса соврёт о
// месте тела.
//
// SHA-1 объекта считается по частям: заголовок и тело лежат в разных
// буферах, а sha1 из sha1.S ест один непрерывный буфер. Поэтому здесь свой
// поточный SHA-1 — odbio_sha1_2: блок 64 байта, w[80], состояние и счётчики в
// кадре стека, без .bss. Заголовок для него собирается в 32-байтном буфере
// стека object_sha.
//
// Регистры: всё состояние вызовов — в кадре и x19-x28 (callee-saved на
// границе функций); odbio_sha1_block сохраняет x19-x24 сам. Стек выровнен на
// 16. Байты за пределами переданных буферов не читаются. Little-endian.

    .text
    .align 4

// Число корректных строк objects.idx: x0 = число или -1.
    .global odb_open
    .global odb_open_end

odb_open:
    stp     x29, x30, [sp, #-48]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    ldr     x19, [x0]                // начало индекса
    ldr     x20, [x0, #8]
    add     x20, x19, x20            // конец данных
    mov     x21, #0                  // корректных строк
.Lopn_line:
    cmp     x19, x20
    b.hs    .Lopn_done               // строк не осталось
    mov     x0, x19
    mov     x1, x20
    bl      odb_idx_parse_line
    cbz     x0, .Lopn_bad            // неверная строка
    add     x21, x21, #1
.Lopn_eol:
    cmp     x19, x20
    b.hs    .Lopn_line               // последняя строка без '\n'
    ldrb    w9, [x19]
    cmp     w9, #10
    b.eq    .Lopn_next
    add     x19, x19, #1
    b       .Lopn_eol
.Lopn_next:
    add     x19, x19, #1             // через '\n'
    b       .Lopn_line
.Lopn_done:
    mov     x0, x21
    b       .Lopn_ret
.Lopn_bad:
    mov     x0, #-1
.Lopn_ret:
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #48
    ret
odb_open_end:

// Объект по 40 hex: x0 = длина тела в буфере или -1 / -4 / 0 / -2 / -3.
    .align 4
    .global odb_get
    .global odb_get_end

odb_get:
    stp     x29, x30, [sp, #-64]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    mov     x19, x0                  // запрос
    ldr     x0, [x19]                // индекс
    ldr     x1, [x19, #8]
    ldr     x2, [x19, #16]           // 40 hex
    bl      odb_idx_find
    cmp     x0, #-1
    b.eq    .Log_bad                 // неверная строка индекса
    cbz     x0, .Log_none            // объекта нет
    mov     x20, x3                  // размер из индекса
    ldr     x21, [x19, #48]          // вместимость
    cmp     x21, x20
    b.lo    .Log_small               // не влезло: тело не читается
    mov     x22, x2                  // смещение в objects.bin
    ldr     x23, [x19, #24]          // callback чтения
    ldr     x0, [x19, #32]           // контекст
    mov     x1, x22
    ldr     x2, [x19, #40]           // буфер
    mov     x3, x20
    blr     x23
    tbnz    x0, #63, .Log_fail       // отказ callback
    cmp     x0, x20
    b.ne    .Log_fail                // дочитано не столько, сколько просили
    mov     x0, x20
    b       .Log_ret
.Log_none:
    mov     x0, #-4
    b       .Log_ret
.Log_bad:
    mov     x0, #-1
    b       .Log_ret
.Log_small:
    mov     x0, #-3
    b       .Log_ret
.Log_fail:
    mov     x0, #-2
.Log_ret:
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #64
    ret
odb_get_end:

// Запись объекта: тело, затем строка индекса. x0 = 1 / -1 / -2.
// Кадр: [0..31] запрос object_sha, [32..51] 20 байт SHA, [52..71] цифры.
    .align 4
    .global odb_put
    .global odb_put_end

odb_put:
    stp     x29, x30, [sp, #-64]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    sub     sp, sp, #96
    mov     x19, x0                  // запрос
    cbz     x19, .Lop_bad            // нулевой запрос
    ldr     w20, [x19]               // тип
    cmp     w20, #1
    b.lo    .Lop_bad
    cmp     w20, #4
    b.hi    .Lop_bad
    ldr     x21, [x19, #16]          // длина тела
    ldr     x22, [x19, #56]          // адрес текущей длины bin (может быть 0)
    mov     x23, #0                  // 1 — смещение берём из памяти
    cbz     x22, .Lop_body
    ldr     x24, [x22]               // смещение — текущая длина bin
    mov     x23, #1
.Lop_body:
    ldr     x0, [x19, #32]           // контекст
    ldr     x1, [x19, #8]            // тело
    mov     x2, x21
    ldr     x9, [x19, #24]           // callback: дописать тело в bin
    blr     x9
    tbnz    x0, #63, .Lop_fail       // отказ callback
    cbz     x23, .Lop_offset
    cmp     x0, x24
    b.ne    .Lop_fail                // callback записал не туда, куда покажет строка
    add     x9, x24, x21
    str     x9, [x22]                // текущая длина bin выросла на длину тела
    b       .Lop_sha
.Lop_offset:
    mov     x24, x0                  // смещение вернул callback
.Lop_sha:
    str     x20, [sp, #0]            // запрос object_sha: тип, тело, длина, буфер
    ldr     x9, [x19, #8]
    str     x9, [sp, #8]
    str     x21, [sp, #16]
    add     x9, sp, #32
    str     x9, [sp, #24]
    mov     x0, sp
    bl      object_sha
    cmp     x0, #1
    b.ne    .Lop_bad                 // тип проверен выше, сюда не попадаем
    add     x0, sp, #32              // 20 байт sha
    ldr     x1, [x19, #48]           // буфер строки индекса
    bl      sha_bin_to_hex           // 40 строчных hex
    ldr     x22, [x19, #48]          // начало строки
    mov     w9, #0x20
    strb    w9, [x22, #40]           // пробел
    add     w9, w20, #0x30
    strb    w9, [x22, #41]           // тип — одна цифра 1..4
    mov     w9, #0x20
    strb    w9, [x22, #42]           // пробел
    add     x0, x22, #43
    mov     x1, x24                  // смещение
    add     x2, sp, #52              // 20 байт под цифры
    bl      odbio_put_dec
    mov     w9, #0x20
    strb    w9, [x0]                 // пробел
    add     x0, x0, #1
    mov     x1, x21                  // размер
    add     x2, sp, #52
    bl      odbio_put_dec
    mov     w9, #10
    strb    w9, [x0]                 // '\n'
    add     x0, x0, #1
    sub     x23, x0, x22             // длина строки
    ldr     x0, [x19, #32]           // контекст
    mov     x1, x22                  // строка
    mov     x2, x23
    ldr     x9, [x19, #40]           // callback: дописать строку в idx
    blr     x9
    tbnz    x0, #63, .Lop_fail
    mov     x0, #1
    b       .Lop_ret
.Lop_bad:
    mov     x0, #-1
    b       .Lop_ret
.Lop_fail:
    mov     x0, #-2
.Lop_ret:
    add     sp, sp, #96
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #64
    ret
odb_put_end:

// SHA-1 объекта git: x0 = 1 (20 байт в буфере) или 0 — неверный тип.
    .align 4
    .global object_sha
    .global object_sha_end

object_sha:
    stp     x29, x30, [sp, #-32]!
    stp     x19, x20, [sp, #16]
    sub     sp, sp, #32              // заголовок "<тип> <размер>\0"
    mov     x19, x0                  // запрос
    ldr     w0, [x19]                // тип
    ldr     w1, [x19, #16]           // размер (ESI obj_header_encode, 32 бита)
    mov     x2, sp
    bl      obj_header_encode
    cbz     x0, .Lsha_bad            // неверный тип
    mov     x20, x0                  // длина заголовка
    mov     x0, sp                   // заголовок
    mov     x1, x20
    ldr     x2, [x19, #8]            // тело
    ldr     x3, [x19, #16]           // длина тела
    ldr     x4, [x19, #24]           // буфер на 20 байт
    bl      odbio_sha1_2
    mov     x0, #1
    b       .Lsha_ret
.Lsha_bad:
    mov     x0, #0
.Lsha_ret:
    add     sp, sp, #32
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #32
    ret
object_sha_end:

// Поточный SHA-1 от двух кусков подряд: x0 = данные 1, x1 = длина 1,
// x2 = данные 2, x3 = длина 2, x4 = буфер дайджеста на 20 байт.
// Второй кусок может быть пустым. Кадр: [0] блок 64 байта, [64] w[80],
// [384] состояние, [408] сколько байт блока заполнено, [416] сколько байт
// скормлено всего, [424] источник на время счёта блока, [432] остаток длины
// на время счёта блока, [440] куда писать дайджест, [448] данные второй
// части, [456] её длина, [464] 1 — кормим первую часть, 2 — вторую.
odbio_sha1_2:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    stp     x23, x24, [sp, #-16]!
    stp     x25, x26, [sp, #-16]!
    stp     x27, x28, [sp, #-16]!
    sub     sp, sp, #480
    str     x4, [sp, #440]           // буфер дайджеста
    str     x2, [sp, #448]           // вторая часть
    str     x3, [sp, #456]
    mov     x9, #1
    str     x9, [sp, #464]           // part = 1
    str     xzr, [sp, #408]          // заполнено байт блока
    str     xzr, [sp, #416]          // скормлено байт всего
    movz    w9, #0x2301
    movk    w9, #0x6745, lsl #16
    str     w9, [sp, #384]
    movz    w9, #0xAB89
    movk    w9, #0xEFCD, lsl #16
    str     w9, [sp, #388]
    movz    w9, #0xDCFE
    movk    w9, #0x98BA, lsl #16
    str     w9, [sp, #392]
    movz    w9, #0x5476
    movk    w9, #0x1032, lsl #16
    str     w9, [sp, #396]
    movz    w9, #0xE1F0
    movk    w9, #0xC3D2, lsl #16
    str     w9, [sp, #400]
    mov     x19, x1                  // остаток текущей части
    mov     x20, x0                  // источник
.Lh_feed:
    cbnz    x19, .Lh_bytes
    ldr     x9, [sp, #464]
    cmp     x9, #1
    b.ne    .Lh_final                // обе части скормлены
    mov     x9, #2
    str     x9, [sp, #464]
    ldr     x20, [sp, #448]
    ldr     x19, [sp, #456]
    b       .Lh_feed
.Lh_bytes:
    mov     x9, #64
    ldr     x10, [sp, #408]
    sub     x9, x9, x10              // сколько влезет в текущий блок
    cmp     x19, x9
    b.hs    .Lh_chunk
    mov     x9, x19
.Lh_chunk:
    ldr     x10, [sp, #408]
    add     x11, sp, x10             // блок + заполненная часть
    mov     x12, x9                  // длина порции
    mov     x13, #0
.Lh_copy:
    cmp     x13, x12
    b.hs    .Lh_copied
    ldrb    w14, [x20, x13]
    strb    w14, [x11, x13]
    add     x13, x13, #1
    b       .Lh_copy
.Lh_copied:
    add     x20, x20, x12            // источник за порцией
    ldr     x10, [sp, #408]
    add     x10, x10, x12
    str     x10, [sp, #408]
    ldr     x11, [sp, #416]
    add     x11, x11, x12
    str     x11, [sp, #416]
    sub     x19, x19, x12
    cmp     x10, #64
    b.ne    .Lh_feed                 // блок ещё не полон
    str     xzr, [sp, #408]
    str     x20, [sp, #424]
    str     x19, [sp, #432]
    mov     x0, sp
    bl      odbio_sha1_block
    ldr     x20, [sp, #424]
    ldr     x19, [sp, #432]
    b       .Lh_feed
.Lh_final:
    ldr     x8, [sp, #408]
    mov     w9, #0x80
    strb    w9, [sp, x8]
    add     x8, x8, #1
    cmp     x8, #56
    b.ls    .Lh_pad                  // бит длины хватает места в блоке
    mov     x9, x8                   // добить блок нулями
.Lh_zero1:
    cmp     x9, #64
    b.hs    .Lh_zero1_done
    strb    wzr, [sp, x9]
    add     x9, x9, #1
    b       .Lh_zero1
.Lh_zero1_done:
    mov     x0, sp
    bl      odbio_sha1_block
    mov     x8, #0
.Lh_pad:
    mov     x9, x8                   // нули до бита длины
.Lh_zero2:
    cmp     x9, #56
    b.hs    .Lh_len
    strb    wzr, [sp, x9]
    add     x9, x9, #1
    b       .Lh_zero2
.Lh_len:
    ldr     x9, [sp, #416]           // всего байт
    lsl     x9, x9, #3               // длина в битах
    rev     x9, x9                   // старший байт первым, как у git
    str     x9, [sp, #56]
    mov     x0, sp
    bl      odbio_sha1_block
    ldr     x9, [sp, #440]           // куда писать дайджест
    mov     x10, #0
.Lh_store:
    cmp     x10, #5
    b.hs    .Lh_ret
    add     x11, sp, #384
    ldr     w12, [x11, x10, lsl #2]
    rev     w12, w12
    str     w12, [x9, x10, lsl #2]
    add     x10, x10, #1
    b       .Lh_store
.Lh_ret:
    add     sp, sp, #480
    ldp     x27, x28, [sp], #16
    ldp     x25, x26, [sp], #16
    ldp     x23, x24, [sp], #16
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret
odbio_sha1_2_end:

// Сжатие одного блока кадра odbio_sha1_2: x0 = база кадра.
// Регистры x19-x24 сохраняет сам (в кадре вызывающего они живые).
odbio_sha1_block:
    stp     x29, x30, [sp, #-16]!
    stp     x19, x20, [sp, #-16]!
    stp     x21, x22, [sp, #-16]!
    stp     x23, x24, [sp, #-16]!
    mov     x9, x0
    mov     x1, #0
.Lb_load:
    cmp     x1, #16
    b.hs    .Lb_extend_start
    ldr     w2, [x9, x1, lsl #2]     // блок
    rev     w2, w2
    add     x3, x9, #64
    str     w2, [x3, x1, lsl #2]
    add     x1, x1, #1
    b       .Lb_load
.Lb_extend_start:
    add     x3, x9, #64              // база расписания
.Lb_extend:
    cmp     x1, #80
    b.hs    .Lb_state
    sub     x4, x1, #3
    ldr     w2, [x3, x4, lsl #2]
    sub     x4, x1, #8
    ldr     w5, [x3, x4, lsl #2]
    eor     w2, w2, w5
    sub     x4, x1, #14
    ldr     w5, [x3, x4, lsl #2]
    eor     w2, w2, w5
    sub     x4, x1, #16
    ldr     w5, [x3, x4, lsl #2]
    eor     w2, w2, w5
    ror     w2, w2, #31              // rol 1
    str     w2, [x3, x1, lsl #2]
    add     x1, x1, #1
    b       .Lb_extend
.Lb_state:
    add     x3, x9, #384
    ldp     w19, w20, [x3]           // a, b
    ldp     w21, w22, [x3, #8]       // c, d
    ldr     w23, [x3, #16]           // e
    mov     x24, #0
.Lb_round:
    cmp     x24, #20
    b.lo    .Lb_f1
    cmp     x24, #40
    b.lo    .Lb_f2
    cmp     x24, #60
    b.lo    .Lb_f3
    eor     w10, w20, w21            // f4
    eor     w10, w10, w22
    movz    w11, #0xC1D6
    movk    w11, #0xCA62, lsl #16
    b       .Lb_f_done
.Lb_f1:
    and     w10, w20, w21            // f1
    bic     w12, w22, w20
    orr     w10, w10, w12
    movz    w11, #0x7999
    movk    w11, #0x5A82, lsl #16
    b       .Lb_f_done
.Lb_f2:
    eor     w10, w20, w21            // f2
    eor     w10, w10, w22
    movz    w11, #0xEBA1
    movk    w11, #0x6ED9, lsl #16
    b       .Lb_f_done
.Lb_f3:
    and     w10, w20, w21            // f3
    and     w12, w20, w22
    orr     w10, w10, w12
    and     w12, w21, w22
    orr     w10, w10, w12
    movz    w11, #0xBCDC
    movk    w11, #0x8F1B, lsl #16
.Lb_f_done:
    ror     w12, w19, #27            // rol(a, 5)
    add     w12, w12, w10
    add     w12, w12, w23
    add     w12, w12, w11
    add     x13, x9, #64
    ldr     w14, [x13, x24, lsl #2]
    add     w12, w12, w14            // temp = rol(a,5)+f+e+k+w[i]
    mov     w23, w22                 // e = d
    mov     w22, w21                 // d = c
    ror     w11, w20, #2             // rol(b, 30) = c
    mov     w21, w11
    mov     w20, w19                 // b = a
    mov     w19, w12                 // a = temp
    add     x24, x24, #1
    cmp     x24, #80
    b.lo    .Lb_round
    add     x3, x9, #384
    ldr     w10, [x3]
    add     w10, w10, w19
    str     w10, [x3]
    ldr     w10, [x3, #4]
    add     w10, w10, w20
    str     w10, [x3, #4]
    ldr     w10, [x3, #8]
    add     w10, w10, w21
    str     w10, [x3, #8]
    ldr     w10, [x3, #12]
    add     w10, w10, w22
    str     w10, [x3, #12]
    ldr     w10, [x3, #16]
    add     w10, w10, w23
    str     w10, [x3, #16]
    ldp     x23, x24, [sp], #16
    ldp     x21, x22, [sp], #16
    ldp     x19, x20, [sp], #16
    ldp     x29, x30, [sp], #16
    ret
odbio_sha1_block_end:

// Десятичная запись u64: x0 = буфер, x1 = значение, x2 = 20 байт под цифры
// (пишутся с конца). x0 = адрес за последней цифрой.
odbio_put_dec:
    add     x3, x2, #19              // сюда ляжет последняя цифра
    mov     x4, x1                   // значение
    mov     x5, #0                   // число цифр
.Ldec_digit:
    mov     x6, #10
    udiv    x7, x4, x6
    msub    x8, x7, x6, x4           // остаток
    add     w8, w8, #0x30
    strb    w8, [x3]
    sub     x3, x3, #1
    add     x5, x5, #1
    mov     x4, x7
    cbnz    x4, .Ldec_digit
    add     x3, x3, #1               // первая цифра
.Ldec_copy:
    ldrb    w8, [x3]
    strb    w8, [x0]
    add     x3, x3, #1
    add     x0, x0, #1
    sub     x5, x5, #1
    cbnz    x5, .Ldec_copy
    ret
odbio_put_dec_end:

    .section .note.GNU-stack,"",%progbits
