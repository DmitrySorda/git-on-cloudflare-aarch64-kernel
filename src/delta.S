// Дельта git: из базового объекта строит целевой потоком инструкций copy/insert.
// Порт x86-64 ядра (src/delta.asm, src/deltaapply.asm основного проекта),
// символы и аргументы 1:1 — x0/x1/x2... вместо RDI/RSI/RDX...:
//
//   delta_varint:        x0 = значение (младшие 32 бита), x1 = буфер.
//                        x0 = длина (1..5), семь бит на байт, старший бит —
//                        продолжение.
//   delta_insert_instr:  w0 = счётчик 1..127, x1 = байты, x2 = буфер.
//                        x0 = 1 + счётчик.
//   delta_copy_instr:    w0 = смещение (u32), w1 = длина 1..65536, x2 = буфер.
//                        x0 = длина записи (2..8).
//   delta_emit_copies:   w0 = смещение (u32), w1 = длина (u32, не 0),
//                        x2 = буфер. x0 = записано байт; длины больше 65536
//                        режутся на несколько copy.
//   delta_flush_literals: x0 = байты, w1 = сколько (u32), x2 = буфер.
//                        x0 = записано байт; блоки режутся по 127 байт.
//   delta_match_len:     x0 = база + позиция, x1 = цель + позиция, w2 = предел.
//                        x0 = сколько байт совпало (не больше предела).
//   delta_hash4:         w0 = четыре байта (первый в младшем). w0 = хеш 0..65535.
//   delta_create:        x0 = база, w1 = длина базы, x2 = цель, w3 = длина
//                        цели, x4 = буфер вывода. x0 = длина дельты; 0 — база
//                        длиннее предела, дельту не строим.
//   delta_apply:         x0 = база, x1 = длина базы, x2 = дельта, x3 = длина
//                        дельты, x4 = буфер, x5 = вместимость. x0 = число
//                        записанных байт; -1 — дельта неверна, -2 — не влезло.
//   delta_varint_at:     x0 = данные, x1 = длина, x2 = курсор (смещение).
//                        x0 = 1 — разобрано (x1 = значение, x2 = курсор за
//                        числом); x0 = 0 — обрыв или переполнение 64 бит
//                        (x1 = 0, x2 не сдвинут).
//
// Формат (git delta):
//   varint(размер базы) varint(размер цели) инструкции...
//   copy:   0x80|биты присутствия, затем необязательные байты смещения и
//           размера; размер 0 означает 65536;
//   insert: 1..127, затем столько же байт.
//
// Жадный поиск совпадений повторяет x86-64 один в один: индекс окон по
// четыре байта (хеш-таблица на 65536 гнёзд плюс цепочки предыдущих позиций),
// просмотр не более DELTA_DEPTH кандидатов. Хеш-таблица между вызовами не
// чистится: у каждого вызова своё поколение, и оно лежит в самом гнезде рядом
// с позицией (старшие 13 бит слова). Гнездо считается пустым, если его
// поколение не равно текущему. Цепочкам поколение не нужно: каждая вставка
// переписывает delta_next своей позиции.
//
// Кэш последней базы: модуль помнит пару (указатель, длина) последней
// проиндексированной базы. Если следующий вызов delta_create пришёл с той же
// парой, индекс не перестраивается и поколение не инкрементируется. Условие
// корректности целиком на вызывающем: содержимое базы по этому указателю между
// такими вызовами не меняется (как в x86-64 ядре).
//
// Регистры: внутренние функции (delta_varint, delta_insert_instr,
// delta_copy_instr, delta_emit_copies, delta_flush_literals, delta_match_len,
// delta_hash4) меняют только x0-x16 (w0-w16) и флаги. delta_create держит своё
// состояние в x19-x28 и в кадре стека, delta_apply — в x19-x26 и кадре.
// Callee-saved x19-x28, fp и lr на границе функций сохраняются; стек —
// точечными stp/ldp. Little-endian (AArch64 LE).
//
// Скорости пока не оптимизировались: сравнение совпадений — побайтовое
// (в x86-64 там SSE2 movdqu/pcmpeqb), копирование байт — тоже побайтовое.
// Результаты от этого не зависят; тюнинг — отдельный срез (docs/PORTING.md).

    .equ DELTA_MAX_BASE,  262144     // больше этого базу в индекс не берём
    .equ DELTA_MIN_MATCH, 4          // короче этого совпадение не считаем
    .equ DELTA_DEPTH,     6          // сколько кандидатов цепочки смотрим
    .equ DELTA_HASH_MUL,  0x9E3779B1
    .equ DELTA_GEN_BITS,  19
    .equ DELTA_POS_MASK,  0x7FFFF    // (1 << 19) - 1
    .equ DELTA_GEN_LIMIT, 8192       // 1 << (32 - 19)

    .section .rodata
    .align 3
    .global delta_consts
delta_consts:                        // для make check-tables: сверка с delta.asm
    .word DELTA_MAX_BASE
    .word DELTA_MIN_MATCH
    .word DELTA_DEPTH
    .word DELTA_HASH_MUL
    .word DELTA_GEN_BITS
    .word DELTA_POS_MASK
    .word DELTA_GEN_LIMIT

    .section .bss
    .align 6
delta_head:   .space 65536 * 4       // 256 КБ: поколение << 19 | позиция + 1
    .align 6
delta_next:   .space DELTA_MAX_BASE * 4   // 1 МБ: предыдущая позиция с тем же хешем + 1
delta_gen:    .word 0                // поколение текущего вызова delta_create
delta_last_base: .quad 0             // указатель последней проиндексированной базы
delta_last_len:  .word 0             // её длина
    .global delta_index_builds
delta_index_builds: .word 0          // сколько раз строился индекс базы
    .global delta_index_reuses
delta_index_reuses: .word 0          // сколько вызовов переиспользовали индекс
    .global delta_gen_resets
delta_gen_resets:   .word 0          // сколько раз срабатывал полный сброс таблицы

    .text
    .align 4

// --- varint: семь бит на байт, старший бит — признак продолжения ---
    .global delta_varint
    .global delta_varint_end
delta_varint:
    mov     x3, #0                   // сколько байт записано
    mov     w4, #0x7F
.Ldv_again:
    and     w5, w0, w4
    lsr     w0, w0, #7
    cbz     w0, .Ldv_last
    orr     w5, w5, #0x80
    strb    w5, [x1, x3]
    add     x3, x3, #1
    b       .Ldv_again
.Ldv_last:
    strb    w5, [x1, x3]
    add     x3, x3, #1
    mov     x0, x3
    ret
delta_varint_end:

// --- insert: байт-счётчик и сами байты; меняет w0, x3, w4, x5 ---
// Копирование побайтовое: и источник, и приёмник остаются в пределах
// [0, счётчик) — так же, как полная восьмёрка в x86-64 версии.
    .global delta_insert_instr
    .global delta_insert_instr_end
delta_insert_instr:
    strb    w0, [x2]                 // байт-счётчик
    mov     x3, #0                   // сдвиг в источнике и приёмнике
.Ldi_loop:
    cmp     w3, w0
    b.hs    .Ldi_done
    ldrb    w4, [x1, x3]
    add     x5, x3, #1
    strb    w4, [x2, x5]
    add     x3, x3, #1
    b       .Ldi_loop
.Ldi_done:
    add     x0, x0, #1
    ret
delta_insert_instr_end:

// --- copy: заголовок с битами присутствия и минимально короткие поля ---
// Меняет w0, w1, x3, w4, w6.
    .global delta_copy_instr
    .global delta_copy_instr_end
delta_copy_instr:
    mov     w4, #0x80                // собираемый заголовок
    add     x3, x2, #1               // курсор записи после заголовка
    mov     w6, #1                   // маска бита для байтов смещения
.Ldc_off:
    cbz     w0, .Ldc_off_done
    orr     w4, w4, w6
    strb    w0, [x3], #1
    lsl     w6, w6, #1
    lsr     w0, w0, #8
    b       .Ldc_off
.Ldc_off_done:
    mov     w6, #0x10                // маска бита для байтов размера
    mov     w7, #65536
    cmp     w1, w7
    b.ne    .Ldc_size
    mov     w1, #0                   // 65536 кодируется отсутствием поля
.Ldc_size:
    cbz     w1, .Ldc_size_done
    orr     w4, w4, w6
    strb    w1, [x3], #1
    lsl     w6, w6, #1
    lsr     w1, w1, #8
    b       .Ldc_size
.Ldc_size_done:
    strb    w4, [x2]
    sub     x0, x3, x2
    ret
delta_copy_instr_end:

// --- emit_copies: одна или несколько copy, если совпадение длиннее 65536 ---
// Меняет x0-x13.
    .global delta_emit_copies
    .global delta_emit_copies_end
delta_emit_copies:
    stp     x29, x30, [sp, #-16]!    // lr: внутри bl, его надо сохранить
    mov     x9, x2                   // буфер
    mov     w10, #0                  // записано байт
    mov     w11, w0                  // текущее смещение
    mov     w12, w1                  // остаток длины
.Lec_loop:
    mov     w13, #65536
    cmp     w12, w13
    b.ls    .Lec_have
    b       .Lec_emit
.Lec_have:
    mov     w13, w12
.Lec_emit:
    mov     w0, w11
    mov     w1, w13
    add     x2, x9, x10
    bl      delta_copy_instr
    add     x10, x10, x0
    add     w11, w11, w13
    sub     w12, w12, w13
    cbnz    w12, .Lec_loop
    mov     x0, x10
    ldp     x29, x30, [sp], #16
    ret
delta_emit_copies_end:

// --- flush_literals: литералы блоками не длиннее 127 байт ---
// Меняет x0-x12.
    .global delta_flush_literals
    .global delta_flush_literals_end
delta_flush_literals:
    stp     x29, x30, [sp, #-16]!    // lr: внутри bl, его надо сохранить
    mov     x9, x0                   // источник
    mov     x10, x2                  // буфер
    mov     w12, w1                  // сколько всего
    mov     x11, #0                  // сдвиг в источнике
    mov     x13, #0                  // записано байт
.Lfl_loop:
    cmp     w11, w12
    b.hs    .Lfl_done
    sub     w14, w12, w11            // остаток
    mov     w15, #127
    cmp     w14, w15
    b.ls    .Lfl_have
    mov     w14, w15
.Lfl_have:
    mov     w0, w14
    add     x1, x9, x11
    add     x2, x10, x13
    bl      delta_insert_instr
    add     x13, x13, x0
    sub     x11, x11, #1
    add     x11, x11, x0             // сдвиг += записано - 1
    b       .Lfl_loop
.Lfl_done:
    mov     x0, x13
    ldp     x29, x30, [sp], #16
    ret
delta_flush_literals_end:

// --- match_len: сколько байт совпало, не больше предела ---
// За предел не читается ни один байт (обязательство 3 контракта):
// восьмёрка читается только тогда, когда до предела остаётся не меньше
// восьми байт, хвост — побайтово. Первый различающийся байт находится
// по xor, rbit и clz. Меняет x0, x3-x8.
    .global delta_match_len
    .global delta_match_len_end
delta_match_len:
    mov     x3, #0                   // сколько совпало
.Lml_8:
    sub     w4, w2, w3
    cmp     w4, #8
    b.lo    .Lml_tail
    add     x5, x0, x3
    add     x6, x1, x3
    ldr     x7, [x5]
    ldr     x8, [x6]
    cmp     x7, x8
    b.ne    .Lml_diff
    add     x3, x3, #8
    b       .Lml_8
.Lml_diff:
    eor     x7, x7, x8
    rbit    x7, x7
    clz     x7, x7                   // номер первого различающегося бита
    lsr     x7, x7, #3               // он же номер байта
    add     x3, x3, x7
    b       .Lml_done
.Lml_tail:
    cmp     w2, w3
    b.ls    .Lml_done
    ldrb    w4, [x0, x3]
    ldrb    w5, [x1, x3]
    cmp     w4, w5
    b.ne    .Lml_done
    add     x3, x3, #1
    b       .Lml_tail
.Lml_done:
    mov     x0, x3
    ret
delta_match_len_end:

// --- hash4: перемешивание четырёх байт в 16-битный номер гнезда ---
// Меняет w0, w1.
    .global delta_hash4
    .global delta_hash4_end
delta_hash4:
    mov     w1, #0x79B1
    movk    w1, #0x9E37, lsl #16     // DELTA_HASH_MUL = 0x9E3779B1
    mul     w0, w0, w1               // младшие 32 бита произведения
    lsr     w0, w0, #16
    ret
delta_hash4_end:

// --- create: заголовок, индекс базы, жадный проход по цели ---
// Состояние: x19 = буфер вывода, x20 = база, x21 = цель, w22 = длина базы,
// w23 = длина цели, x24 = поколение << 19, w25 = признак «индекс готов»,
// x26 = записано байт, x27 = delta_head, x28 = delta_next.
// Кадр (128 байт): [sp+0] позиция в цели, [sp+8] начало литералов,
// [sp+16] лучшая длина, [sp+24] лучшая позиция в базе, [sp+32] fp/lr,
// [sp+48] x19/x20, [sp+64] x21/x22, [sp+80] x23/x24, [sp+96] x25/x26,
// [sp+112] x27/x28.
    .global delta_create
    .global delta_create_end
delta_create:
    sub     sp, sp, #128
    stp     x29, x30, [sp, #32]      // fp/lr — за локальными словами
    mov     x29, sp
    stp     x19, x20, [sp, #48]
    stp     x21, x22, [sp, #64]
    stp     x23, x24, [sp, #80]
    stp     x25, x26, [sp, #96]
    stp     x27, x28, [sp, #112]
    mov     x19, x4                  // буфер вывода
    mov     x20, x0                  // база
    mov     x21, x2                  // цель
    mov     w22, w1                  // длина базы
    mov     w23, w3                  // длина цели
    adrp    x27, delta_head
    add     x27, x27, :lo12:delta_head
    adrp    x28, delta_next
    add     x28, x28, :lo12:delta_next
    adrp    x9, delta_gen
    add     x9, x9, :lo12:delta_gen
    ldr     w24, [x9]                // текущее поколение
    mov     w25, #0                  // 0 — индекс строить, 1 — переиспользовать

    // Кэш последней базы: та же пара (указатель, длина) — поколение не растёт,
    // индекс не перестраивается.
    adrp    x10, delta_last_base
    add     x10, x10, :lo12:delta_last_base
    ldr     x11, [x10]
    cmp     x20, x11
    b.ne    .Lgen_bump
    adrp    x12, delta_last_len
    add     x12, x12, :lo12:delta_last_len
    ldr     w13, [x12]
    cmp     w22, w13
    b.ne    .Lgen_bump
    adrp    x13, delta_index_reuses
    add     x13, x13, :lo12:delta_index_reuses
    ldr     w14, [x13]
    add     w14, w14, #1
    str     w14, [x13]
    mov     w25, #1
    b       .Lgen_ready
.Lgen_bump:
    // новое поколение отменяет закрепление прежней базы
    str     xzr, [x10]
    add     w24, w24, #1
    mov     w15, #DELTA_GEN_LIMIT
    cmp     w24, w15
    b.lo    .Lgen_ready
    // 13 бит исчерпаны: один полный сброс таблицы гнёзд
    mov     x12, x27
    mov     w13, #16384              // 16384 * 16 = 256 КБ
.Lclr:
    stp     xzr, xzr, [x12], #16
    subs    w13, w13, #1
    b.ne    .Lclr
    mov     w24, #1
    adrp    x13, delta_gen_resets
    add     x13, x13, :lo12:delta_gen_resets
    ldr     w14, [x13]
    add     w14, w14, #1
    str     w14, [x13]
.Lgen_ready:
    adrp    x9, delta_gen
    add     x9, x9, :lo12:delta_gen
    str     w24, [x9]
    lsl     w24, w24, #DELTA_GEN_BITS

    mov     w9, #DELTA_MAX_BASE
    cmp     w22, w9
    b.hi    .Ltoo_big

    // заголовок: размер базы и размер цели
    mov     w0, w22
    mov     x1, x19
    bl      delta_varint
    mov     x26, x0
    mov     w0, w23
    add     x1, x19, x26
    bl      delta_varint
    add     x26, x26, x0

    // w25 ещё держит признак «индекс готов» (из кэша последней базы)
    mov     w9, #DELTA_MIN_MATCH
    cmp     w22, w9
    b.lo    .Lshort_base             // короткая база: индексировать нечего
    cbnz    w25, .Lindex_done
    b       .Lbuild_entry

.Lshort_base:
    mov     x25, #0                  // позиция в цели
    str     xzr, [sp, #8]            // начало литералов
    b       .Ltail

// --- индекс базы: гнёзда помечаются текущим поколением, затем цепочки ---
.Lbuild_entry:
    adrp    x9, delta_index_builds
    add     x9, x9, :lo12:delta_index_builds
    ldr     w10, [x9]
    add     w10, w10, #1
    str     w10, [x9]
    mov     w16, #DELTA_POS_MASK
    mov     x9, #0                   // позиция в базе
.Lbuild:
    add     x10, x9, #DELTA_MIN_MATCH
    cmp     w10, w22
    b.hi    .Lindex_done
    add     x11, x20, x9
    ldr     w0, [x11]
    bl      delta_hash4
    ldr     w12, [x27, w0, uxtw #2]  // слово гнезда: поколение | позиция + 1
    mov     w13, #0
    cmp     w12, w24
    b.ls    .Lstale_slot
    and     w13, w12, w16
.Lstale_slot:
    str     w13, [x28, x9, lsl #2]   // цепочка чужого поколения не продолжается
    add     w14, w9, #1
    orr     w14, w14, w24            // новое слово гнезда
    str     w14, [x27, w0, uxtw #2]
    add     x9, x9, #1
    b       .Lbuild

// --- индекс готов (построен или взят из кэша): закрепляем базу ---
.Lindex_done:
    adrp    x10, delta_last_base
    add     x10, x10, :lo12:delta_last_base
    str     x20, [x10]
    adrp    x11, delta_last_len
    add     x11, x11, :lo12:delta_last_len
    str     w22, [x11]
    mov     x25, #0                  // позиция в цели
    str     xzr, [sp, #8]            // начало литералов

// --- проход по цели ---
.Lscan:
    add     x10, x25, #DELTA_MIN_MATCH
    cmp     w10, w23
    b.hi    .Ltail
    add     x11, x21, x25
    ldr     w0, [x11]
    bl      delta_hash4
    ldr     w11, [x27, w0, uxtw #2]  // слово гнезда
    mov     w12, #0
    cmp     w11, w24
    b.ls    .Lhead_done
    sub     w12, w11, w24            // кандидат: позиция в базе + 1
.Lhead_done:
    str     xzr, [sp, #16]
    str     xzr, [sp, #24]
    mov     w13, #DELTA_DEPTH
.Lchain:
    cbz     w12, .Lchain_done
    sub     w12, w12, #1
    sub     w14, w22, w12            // база: сколько осталось
    sub     w15, w23, w25            // цель: сколько осталось
    cmp     w14, w15
    b.ls    .Llimit_ok
    mov     w14, w15
.Llimit_ok:
    add     x0, x20, x12
    add     x1, x21, x25
    mov     w2, w14
    bl      delta_match_len
    cmp     x0, #DELTA_MIN_MATCH
    b.lo    .Lchain_next
    ldr     x15, [sp, #16]
    cmp     x0, x15
    b.ls    .Lchain_next
    str     x0, [sp, #16]
    str     x12, [sp, #24]
.Lchain_next:
    ldr     w12, [x28, w12, uxtw #2]
    sub     w13, w13, #1
    cbnz    w13, .Lchain
.Lchain_done:
    ldr     x15, [sp, #16]
    cmp     x15, #DELTA_MIN_MATCH
    b.lo    .Ladvance

    // выписать литералы, накопленные до позиции
    ldr     x16, [sp, #8]
    sub     x15, x25, x16
    cbz     x15, .Lno_literals
    add     x0, x21, x16
    mov     w1, w15
    add     x2, x19, x26
    bl      delta_flush_literals
    add     x26, x26, x0
.Lno_literals:
    ldr     w0, [sp, #24]            // лучшая позиция в базе
    ldr     w1, [sp, #16]            // лучшая длина
    add     x2, x19, x26
    bl      delta_emit_copies
    add     x26, x26, x0
    ldr     x15, [sp, #16]
    add     x25, x25, x15
    str     x25, [sp, #8]
    b       .Lscan
.Ladvance:
    add     x25, x25, #1
    b       .Lscan

.Ltail:
    mov     x25, x23                 // позиция = длина цели
    ldr     x16, [sp, #8]
    sub     x15, x25, x16
    cbz     x15, .Ldone
    add     x0, x21, x16
    mov     w1, w15
    add     x2, x19, x26
    bl      delta_flush_literals
    add     x26, x26, x0
.Ldone:
    mov     x0, x26
    b       .Lret
.Ltoo_big:
    mov     x0, #0
.Lret:
    ldp     x27, x28, [sp, #112]
    ldp     x25, x26, [sp, #96]
    ldp     x23, x24, [sp, #80]
    ldp     x21, x22, [sp, #64]
    ldp     x19, x20, [sp, #48]
    ldp     x29, x30, [sp, #32]
    add     sp, sp, #128
    ret
delta_create_end:

// --- varint из дельты (внутренний): x9 = начало, x10 = конец, x11 = курсор.
// x0 = значение (64 бита), x11 = курсор за числом, w12 = 1 — разобрано,
// 0 — обрыв или переполнение 64 бит. Меняет x0 (значение), x11 (курсор) и
// w12-w17 (флаг и рабочие); x9/x10 — только читает.
.Lda_varint:
    mov     x0, #0
    mov     w13, #0                  // сдвиг следующей семёрки бит
.Lda_vloop:
    cmp     x11, x10
    b.hs    .Lda_vbad                // конец дельты раньше конца числа
    ldrb    w14, [x11]
    add     x11, x11, #1
    ubfx    w15, w14, #0, #7
    cmp     w13, #63
    b.ne    .Lda_vshift
    ubfx    w16, w15, #1, #6
    cbnz    w16, .Lda_vbad           // старше 64 бит: размер не помещается
.Lda_vshift:
    lsl     x15, x15, x13
    orr     x0, x0, x15
    tbnz    w14, #7, .Lda_vmore
    mov     w12, #1
    ret
.Lda_vmore:
    add     w13, w13, #7
    cmp     w13, #64
    b.lo    .Lda_vloop
.Lda_vbad:
    mov     w12, #0
    ret

// --- копирование байт (внутренний): x0 = источник, x1 = приёмник, x2 = длина.
// Блоками 16/8/4/2/1 байт (в x86-64 там rep movsb, у которого та же
// последовательная семантика). Области не перекрываются: база, дельта и буфер
// результата — разные буферы, а приёмник 16-байтного блока читается раньше,
// чем пишется. Меняет x0, x1 (post-index), x3, x4, x2.
.Lda_copy:
    cmp     x2, #16
    b.lo    .Ldac8
.Ldac16:
    ldp     x3, x4, [x0], #16
    stp     x3, x4, [x1], #16
    sub     x2, x2, #16
    cmp     x2, #16
    b.hs    .Ldac16
.Ldac8:
    cmp     x2, #8
    b.lo    .Ldac4
    ldr     x3, [x0], #8
    str     x3, [x1], #8
    sub     x2, x2, #8
.Ldac4:
    tbz     x2, #2, .Ldac2
    ldr     w3, [x0], #4
    str     w3, [x1], #4
.Ldac2:
    tbz     x2, #1, .Ldac1
    ldrh    w3, [x0], #2
    strh    w3, [x1], #2
.Ldac1:
    tbz     x2, #0, .Ldacdone
    ldrb    w3, [x0]
    strb    w3, [x1]
.Ldacdone:
    ret

// --- apply: база плюс инструкции дают целевой объект ---
// x19 = база, x20 = длина базы, x21 = курсор дельты, x22 = конец дельты,
// x23 = начало результата, x24 = курсор результата, x25 = конец буфера,
// x26 = заявленный размер результата.
    .global delta_apply
    .global delta_apply_end
delta_apply:
    stp     x29, x30, [sp, #-112]!
    mov     x29, sp
    stp     x19, x20, [sp, #48]
    stp     x21, x22, [sp, #64]
    stp     x23, x24, [sp, #80]
    stp     x25, x26, [sp, #96]
    mov     x19, x0
    mov     x20, x1
    mov     x21, x2
    add     x22, x2, x3              // первый байт за дельтой
    mov     x23, x4                  // начало результата
    mov     x24, x4                  // курсор результата
    add     x25, x4, x5              // первый байт за буфером
    mov     x9, x2                   // для .Lda_varint: начало данных
    mov     x10, x22                 // его конец
    mov     x11, x2                  // курсор

    bl      .Lda_varint              // размер базы
    cbz     w12, .Lda_bad
    mov     x21, x11                 // курсор дельты за числом
    cmp     x0, x20
    b.ne    .Lda_bad                 // база не та, к которой построена дельта
    bl      .Lda_varint              // размер результата
    cbz     w12, .Lda_bad
    mov     x21, x11                 // курсор дельты за числом
    mov     x26, x0                  // заявленный размер результата

.Lda_loop:
    cmp     x21, x22
    b.hs    .Lda_done
    ldrb    w0, [x21]                // байт инструкции
    add     x21, x21, #1
    tst     w0, #0x80
    b.eq    .Lda_insert

    // --- copy: необязательные байты смещения (0..3) и размера (4..6) ---
    mov     x13, #0                  // смещение в базе
    mov     x14, #0                  // длина копии
    tst     w0, #0x01
    b.eq    .Lda_c2
    cmp     x21, x22
    b.hs    .Lda_bad
    ldrb    w15, [x21]
    add     x21, x21, #1
    orr     x13, x13, x15
.Lda_c2:
    tst     w0, #0x02
    b.eq    .Lda_c3
    cmp     x21, x22
    b.hs    .Lda_bad
    ldrb    w15, [x21]
    add     x21, x21, #1
    lsl     x15, x15, #8
    orr     x13, x13, x15
.Lda_c3:
    tst     w0, #0x04
    b.eq    .Lda_c4
    cmp     x21, x22
    b.hs    .Lda_bad
    ldrb    w15, [x21]
    add     x21, x21, #1
    lsl     x15, x15, #16
    orr     x13, x13, x15
.Lda_c4:
    tst     w0, #0x08
    b.eq    .Lda_c5
    cmp     x21, x22
    b.hs    .Lda_bad
    ldrb    w15, [x21]
    add     x21, x21, #1
    lsl     x15, x15, #24
    orr     x13, x13, x15
.Lda_c5:
    tst     w0, #0x10
    b.eq    .Lda_c6
    cmp     x21, x22
    b.hs    .Lda_bad
    ldrb    w15, [x21]
    add     x21, x21, #1
    orr     x14, x14, x15
.Lda_c6:
    tst     w0, #0x20
    b.eq    .Lda_c7
    cmp     x21, x22
    b.hs    .Lda_bad
    ldrb    w15, [x21]
    add     x21, x21, #1
    lsl     x15, x15, #8
    orr     x14, x14, x15
.Lda_c7:
    tst     w0, #0x40
    b.eq    .Lda_copy_done
    cmp     x21, x22
    b.hs    .Lda_bad
    ldrb    w15, [x21]
    add     x21, x21, #1
    lsl     x15, x15, #16
    orr     x14, x14, x15
.Lda_copy_done:
    cbnz    x14, .Lda_copy_len
    mov     x14, #65536              // размер 0 означает 65536
.Lda_copy_len:
    add     x15, x13, x14            // копия не должна выйти за базу
    cmp     x15, x20
    b.hi    .Lda_bad
    add     x15, x24, x14            // и за буфер вывода
    cmp     x15, x25
    b.hi    .Lda_full
    add     x0, x19, x13             // источник в базе
    mov     x1, x24                  // приёмник — результат
    mov     x2, x14
    bl      .Lda_copy
    add     x24, x24, x14
    b       .Lda_loop

    // --- insert: счётчик 1..127 и столько же байт ---
.Lda_insert:
    mov     w13, w0
    cbz     w13, .Lda_bad            // нулевой литерал недопустим
    sub     x15, x22, x21            // байты литерала должны быть в дельте
    cmp     x15, x13
    b.lo    .Lda_bad
    add     x15, x24, x13            // и влезть в буфер
    cmp     x15, x25
    b.hi    .Lda_full
    mov     x0, x21                  // литерал из дельты
    mov     x1, x24
    mov     x2, x13
    bl      .Lda_copy
    add     x21, x21, x13
    add     x24, x24, x13
    b       .Lda_loop

.Lda_done:
    sub     x15, x24, x23            // результат должен совпасть с заявленным
    cmp     x15, x26
    b.ne    .Lda_bad
    mov     x0, x15
    b       .Lda_ret
.Lda_bad:
    mov     x0, #-1
    b       .Lda_ret
.Lda_full:
    mov     x0, #-2
.Lda_ret:
    ldp     x25, x26, [sp, #96]
    ldp     x23, x24, [sp, #80]
    ldp     x21, x22, [sp, #64]
    ldp     x19, x20, [sp, #48]
    ldp     x29, x30, [sp], #112
    ret
delta_apply_end:

// --- varint_at: разбор varint формата дельты по смещению ---
// x0 = данные, x1 = длина, x2 = курсор. Читает только байты [0, длина).
    .global delta_varint_at
    .global delta_varint_at_end
delta_varint_at:
    stp     x29, x30, [sp, #-16]!
    mov     x8, x0                   // начало данных
    mov     x7, x2                   // переданный курсор — на случай отказа
    mov     x9, x0
    add     x10, x0, x1              // первый байт за данными
    add     x11, x0, x2              // курсор-указатель
    bl      .Lda_varint
    cbz     w12, .Ldva_bad
    sub     x2, x11, x8              // курсор за числом — снова смещение
    mov     x1, x0                   // значение
    mov     x0, #1
    b       .Ldva_ret
.Ldva_bad:
    mov     x2, x7                   // курсор не сдвинут
    mov     x1, #0
    mov     x0, #0
.Ldva_ret:
    ldp     x29, x30, [sp], #16
    ret
delta_varint_at_end:

    .section .note.GNU-stack,"",%progbits
