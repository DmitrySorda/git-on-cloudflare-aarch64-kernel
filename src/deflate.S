// deflate: сжатие zlib-потока (RFC 1950/1951) — фиксированные и динамические
// блоки, отложенные совпадения LZ77. Порт x86-64 ядра 1:1 по символам и
// аргументам: src/deflate.asm (put_bits/put_huff/put_literal/put_match,
// цепочки LZ77, делфикс) и src/huff.asm (lz_tokenize/lz_token_body,
// count_tokens, build_clc, cost_fixed/cost_dynamic, emit_block/emit_dynamic,
// deflate_dyn/deflate_dyn_lim/deflate_multi).
//
// Контракты (x0/x1/x2 вместо RDI/RSI/RDX):
//   deflate_fixed:   x0 = данные, x1 = длина, x2 = буфер вывода. x0 = число
//                    записанных байт. Поток zlib целиком: заголовок 0x78 0x01,
//                    один блок BFINAL=1 BTYPE=01, трейлер Adler-32.
//   deflate_dyn:     то же, предел блока TOK_MAX = 262144.
//   deflate_dyn_lim: x0 = данные, x1 = длина, x2 = буфер, w3 = предел блока в
//                    байтах. Динамический блок, если он короче фиксированного;
//                    данные длиннее предела — несколько блоков (deflate_multi).
//   deflate_multi:   то же самое, что deflate_dyn_lim при данных > предела.
//   put_bits:        x0 = значение (младшими битами вперёд), w1 = число бит.
//   put_huff:        x0 = код, w1 = длина кода (старший бит кода первым).
//   put_literal:     w0 = литерал фиксированного кода (0..287).
//   put_match:       w0 = длина 3..258, w1 = расстояние 1..32768.
//   lz_tokenize:     x0 = данные, x1 = длина, x2 = массив токенов (u32).
//                    x0 = число токенов. Литерал — 0..255, совпадение —
//                    0x80000000 | (длина << 16) | расстояние.
//   lz_token_body:   x0 = данные, x1 = конец блока (абсолютная позиция),
//                    x2 = массив токенов, w3 = начало блока; цепочки НЕ
//                    сбрасывает (блоки после первого).
//   count_tokens:    x0 = токены, w1 = число токенов; заполняет freq_lit,
//                    freq_dist и extra_bits.
//   hash_at:         w0 = позиция -> w0 = хеш трёх байт (13 бит).
//   chain_insert:    w0 = позиция; вставляет её в цепочку своего хеша.
//   chain_find:      w0 = позиция; ищет лучшее совпадение -> best_len/best_dist
//                    (не больше 16 кандидатов, как в x86-64).
//   chain_reset:     обнуляет hash_tab[8192].
//
// Соглашение о регистрах (это замена rbx/rbp/r12-r14 оригинала):
//   x19 = курсор вывода, x20 = аккумулятор бит, x21 = число бит в нём;
//   x22 = база данных, x23 = конец данных (абсолютная позиция) — их читают
//   hash_at/chain_find, а выставляют deflate_fixed и lz_token_body.
//   put_bits/put_huff/put_literal портят x0-x6, put_match — x0-x17,
//   chain_* — x0-x17: x19-x23 они не трогают (кроме put_bits, который двигает
//   битовое состояние), поэтому вызывающий держит их в callee-saved.
//
// Стек: deflate_fixed 96 байт, lz_token_body 112, count_tokens 48,
// build_clc 48, deflate_multi 96, deflate_dyn_lim 64, emit_dynamic 64,
// chain_find 48, put_match 16, остальные — 16 байт под lr. Little-endian (AArch64 LE).
//
// Не оптимизировалось: сравнение совпадений побайтовое (в x86-64 там SSE2
// movdqu/pcmpeqb/pmovmskb/bsf), копирование байт — тоже побайтовое. На
// РЕЗУЛЬТАТ это не влияет (сверено с x86-64 ядром байт в байт), на время —
// влияет; тюнинг после функционального паритета.

    .equ CHAIN_MAX, 16                // сколько кандидатов цепочки смотрим
    .equ LAZY_MAX,  258               // при такой длине откладывать нечего
    .equ WINDOW,    32768
    .equ TOK_MAX,   262144
    .equ LIT_N,     286
    .equ DIST_N,    30
    .equ MAX_BITS,  15
    .equ CLC_BITS,  7
    .equ CLC_N,     19

    .section .rodata
    .align 3
// Таблицы кодов длин и расстояний — байт в байт как в x86-64 deflate.asm,
// включая отсутствие выравнивания между ними (dist_base лежит по смещению 87).
    .global len_base
len_base:
    .hword 3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43
    .hword 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258
    .global len_extra
len_extra:
    .byte 0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2
    .byte 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0
    .global dist_base
dist_base:
    .word 1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193
    .word 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193
    .word 12289, 16385, 24577
    .global dist_extra
dist_extra:
    .byte 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6
    .byte 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13

    .align 4
// Для make check-tables: сверка с %define из deflate.asm и huff.asm.
    .global defl_consts
defl_consts:
    .word CHAIN_MAX
    .word LAZY_MAX
    .word WINDOW
    .word TOK_MAX
    .word LIT_N
    .word DIST_N
    .word MAX_BITS
    .word CLC_BITS

    .section .bss
    .align 6
hash_tab:       .space 8192 * 4
hprev:          .space 32768 * 4
best_len:       .word 0
best_dist:      .word 0
chain_left:     .word 0
freq_lit:       .space LIT_N * 4
freq_dist:      .space DIST_N * 4
lens_lit:       .space LIT_N
lens_dist:      .space DIST_N
lens_clc:       .space CLC_N
code_lit:       .space LIT_N * 4
code_dist:      .space DIST_N * 4
code_clc:       .space CLC_N * 4
cl_freq:        .space CLC_N * 4
bl_count:       .space 40 * 4         // рабочий массив huff_codes
extra_bits:     .word 0
tok_count:      .word 0
emit_i:         .word 0
emit_len:       .word 0
emit_dist:      .word 0
emit_idx:       .word 0
hlit:           .word 0
hdist:          .word 0
hclen:          .word 0
cost_fix:       .word 0
blk_final:      .word 0
blk_limit:      .word 0
blk_size:       .word 0
defl_out_start: .quad 0
    .align 6
tok_buf:        .space TOK_MAX * 4   // массив токенов (1 МиБ, как в x86-64)

    .text
    .align 4

// --- битовый вывод -------------------------------------------------------
// put_bits: x0 = значение (младший бит первым), w1 = сколько бит. Состояние
// битового потока — в x19 (вывод), x20 (аккумулятор), x21 (бит в нём).
    .global put_bits
    .global put_bits_end
put_bits:
    mov     x4, x0
    mov     w5, w1
.Lpb_loop:
    cbz     w5, .Lpb_flush
    and     x6, x4, #1
    lsl     x6, x6, x21
    orr     x20, x20, x6
    add     w21, w21, #1
    lsr     x4, x4, #1
    sub     w5, w5, #1
    b       .Lpb_loop
.Lpb_flush:
    cmp     w21, #8
    b.lo    .Lpb_done
    strb    w20, [x19]
    add     x19, x19, #1
    lsr     x20, x20, #8
    sub     w21, w21, #8
    b       .Lpb_flush
.Lpb_done:
    ret
put_bits_end:

// put_huff: x0 = код, w1 = длина; код пишется старшим битом вперёд, поэтому
// перед put_bits он обращается.
    .global put_huff
    .global put_huff_end
put_huff:
    stp     x29, x30, [sp, #-16]!
    mov     w2, #0                   // обращённый код
    mov     w3, w1
.Lph_rev:
    lsl     w2, w2, #1
    and     w4, w0, #1
    orr     w2, w2, w4
    lsr     w0, w0, #1
    sub     w3, w3, #1
    cbnz    w3, .Lph_rev
    mov     w0, w2
    bl      put_bits
    ldp     x29, x30, [sp], #16
    ret
put_huff_end:

// put_literal: w0 = символ фиксированного кода; хвостовой переход в put_huff
// (в x86-64 там jmp put_huff).
    .global put_literal
    .global put_literal_end
put_literal:
    cmp     w0, #143
    b.hi    .Lpl_mid
    add     w0, w0, #0x30
    mov     w1, #8
    b       put_huff
.Lpl_mid:
    cmp     w0, #255
    b.hi    .Lpl_short
    sub     w0, w0, #144
    add     w0, w0, #0x190
    mov     w1, #9
    b       put_huff
.Lpl_short:
    cmp     w0, #279
    b.hi    .Lpl_high
    sub     w0, w0, #256
    mov     w1, #7
    b       put_huff
.Lpl_high:
    sub     w0, w0, #280
    add     w0, w0, #0xC0
    mov     w1, #8
    b       put_huff
put_literal_end:

// put_match: w0 = длина (3..258), w1 = расстояние (1..32768) — фиксированные
// коды длин и расстояний. Состояние держим в x10-x17: put_literal/put_bits
// портят только x0-x6.
    .global put_match
    .global put_match_end
put_match:
    stp     x29, x30, [sp, #-16]!
    mov     w10, w0                  // длина
    mov     w11, w1                  // расстояние
    adrp    x12, len_base
    add     x12, x12, :lo12:len_base
    mov     w13, #0
.Lpm_len:
    ldrh    w14, [x12, w13, uxtw #1]
    cmp     w14, w10
    b.hi    .Lpm_len_done
    add     w13, w13, #1
    cmp     w13, #29
    b.lo    .Lpm_len
.Lpm_len_done:
    sub     w13, w13, #1             // индекс символа длины
    add     w0, w13, #257
    bl      put_literal
    adrp    x12, len_extra
    add     x12, x12, :lo12:len_extra
    ldrb    w1, [x12, w13, uxtw]     // сколько лишних бит у длины
    cbz     w1, .Lpm_dist
    adrp    x12, len_base
    add     x12, x12, :lo12:len_base
    ldrh    w14, [x12, w13, uxtw #1]
    sub     w0, w10, w14
    bl      put_bits
.Lpm_dist:
    adrp    x12, dist_base
    add     x12, x12, :lo12:dist_base
    mov     w13, #0
.Lpm_dloop:
    ldr     w14, [x12, w13, uxtw #2]
    cmp     w14, w11
    b.hi    .Lpm_ddone
    add     w13, w13, #1
    cmp     w13, #30
    b.lo    .Lpm_dloop
.Lpm_ddone:
    sub     w13, w13, #1             // индекс символа расстояния
    mov     w0, w13
    mov     w1, #5
    bl      put_huff
    adrp    x12, dist_extra
    add     x12, x12, :lo12:dist_extra
    ldrb    w1, [x12, w13, uxtw]
    cbz     w1, .Lpm_done
    adrp    x12, dist_base
    add     x12, x12, :lo12:dist_base
    ldr     w14, [x12, w13, uxtw #2]
    sub     w0, w11, w14
    bl      put_bits
.Lpm_done:
    ldp     x29, x30, [sp], #16
    ret
put_match_end:

// --- цепочки LZ77 --------------------------------------------------------
// chain_reset: обнуляет таблицу хешей перед новым потоком (hprev не чистится:
// внутрь неё попадают только через головы, а головы сброшены). Меняет x0-x2.
    .global chain_reset
    .global chain_reset_end
chain_reset:
    adrp    x0, hash_tab
    add     x0, x0, :lo12:hash_tab
    mov     w2, #8192
.Lcr_loop:
    str     wzr, [x0], #4
    subs    w2, w2, #1
    b.ne    .Lcr_loop
    ret
chain_reset_end:

// hash_at: w0 = позиция -> w0 = 13-битный хеш трёх байт из [x22 + позиция].
// Меняет x0-x3.
    .global hash_at
    .global hash_at_end
hash_at:
    add     x1, x22, x0
    ldrb    w2, [x1]
    lsl     w2, w2, #8
    ldrb    w3, [x1, #1]
    lsl     w3, w3, #4
    eor     w2, w2, w3
    ldrb    w3, [x1, #2]
    eor     w2, w2, w3
    and     w0, w2, #8191
    ret
hash_at_end:

// chain_insert: w0 = позиция; пишет её в голову цепочки своего хеша, а прежнюю
// голову — в hprev[позиция & 32767]. Меняет x0-x4 и x10.
    .global chain_insert
    .global chain_insert_end
chain_insert:
    stp     x29, x30, [sp, #-16]!
    mov     w10, w0
    bl      hash_at
    adrp    x1, hash_tab
    add     x1, x1, :lo12:hash_tab
    ldr     w2, [x1, w0, uxtw #2]    // прежняя голова цепочки
    and     w3, w10, #32767
    adrp    x4, hprev
    add     x4, x4, :lo12:hprev
    str     w2, [x4, w3, uxtw #2]
    add     w2, w10, #1              // в голове лежит позиция + 1
    str     w2, [x1, w0, uxtw #2]
    ldp     x29, x30, [sp], #16
    ret
chain_insert_end:

// chain_find: w0 = позиция; среди уже вставленных позиций своего хеша ищет
// лучшее совпадение -> best_len (0 — совпадения нет) и best_dist. Не больше
// CHAIN_MAX кандидатов, цепочка обязана убывать, расстояние не больше WINDOW,
// длина не больше LAZY_MAX и не дальше конца данных (x23).
// Меняет x0-x18; x19-x28 и стек сохраняются.
    .global chain_find
    .global chain_find_end
chain_find:
    stp     x29, x30, [sp, #-48]!
    mov     w10, w0                  // позиция
    bl      hash_at
    adrp    x1, best_len
    add     x1, x1, :lo12:best_len
    str     wzr, [x1]
    adrp    x2, best_dist
    add     x2, x2, :lo12:best_dist
    str     wzr, [x2]
    adrp    x3, hash_tab
    add     x3, x3, :lo12:hash_tab
    ldr     w4, [x3, w0, uxtw #2]    // голова цепочки (позиция + 1)
    cbz     w4, .Lcf_done
    sub     w4, w4, #1               // кандидат
    adrp    x5, chain_left
    add     x5, x5, :lo12:chain_left
    mov     w6, #CHAIN_MAX
    str     w6, [x5]
.Lcf_chain:
    mov     w7, w4                   // кандидат
    sub     w8, w10, w7              // расстояние
    cbz     w8, .Lcf_done            // нулевая дистанция недопустима
    cmp     w8, #WINDOW
    b.hi    .Lcf_done
    sub     x9, x23, x10             // сколько осталось до конца данных
    cmp     x9, #LAZY_MAX
    b.ls    .Lcf_max
    mov     x9, #LAZY_MAX
.Lcf_max:
    add     x12, x22, x10            // текущая сторона
    add     x13, x22, x7             // сторона кандидата
    mov     x14, #0
.Lcf_cmp:
    cmp     x14, x9
    b.hs    .Lcf_cmp_done
    ldrb    w15, [x12, x14]
    ldrb    w16, [x13, x14]
    cmp     w15, w16
    b.ne    .Lcf_cmp_done
    add     x14, x14, #1
    b       .Lcf_cmp
.Lcf_cmp_done:
    ldr     w15, [x1]
    cmp     w14, w15
    b.ls    .Lcf_next                // не длиннее лучшего — к следующему
    str     w14, [x1]
    str     w8, [x2]
    cmp     w14, #LAZY_MAX
    b.eq    .Lcf_done
.Lcf_next:
    ldr     w6, [x5]
    sub     w6, w6, #1
    str     w6, [x5]
    cbz     w6, .Lcf_done
    and     w16, w7, #32767
    adrp    x17, hprev
    add     x17, x17, :lo12:hprev
    ldr     w4, [x17, w16, uxtw #2]
    cbz     w4, .Lcf_done
    sub     w4, w4, #1
    cmp     w4, w7
    b.hs    .Lcf_done                // цепочка не убывает — стоп
    b       .Lcf_chain
.Lcf_done:
    ldp     x29, x30, [sp], #48
    ret
chain_find_end:

// --- сжатие одним фиксированным блоком -----------------------------------
// deflate_fixed: x0 = данные, x1 = длина, x2 = буфер. x0 = число байт.
// Отложенное совпадение: если на текущей позиции найдено совпадение короче
// LAZY_MAX, проверяется следующая позиция; когда она даёт более длинное,
// здесь пишется литерал. Позиции внутри совпадения тоже заносятся в цепочки.
    .global deflate_fixed
    .global deflate_fixed_end
deflate_fixed:
    sub     sp, sp, #96
    stp     x29, x30, [sp, #16]
    stp     x19, x20, [sp, #32]
    stp     x21, x22, [sp, #48]
    stp     x23, x24, [sp, #64]
    stp     x25, x26, [sp, #80]      // x25/x26 — сохранённые длина и расстояние
    mov     x22, x0                  // данные
    mov     x23, x1                  // конец данных
    mov     x19, x2                  // курсор вывода
    mov     x20, #0                  // аккумулятор бит
    mov     x21, #0                  // сколько бит в аккумуляторе
    adrp    x9, defl_out_start
    add     x9, x9, :lo12:defl_out_start
    str     x2, [x9]
    mov     w9, #0x78
    strb    w9, [x19]
    mov     w9, #0x01
    strb    w9, [x19, #1]
    add     x19, x19, #2
    bl      chain_reset
    mov     w0, #1                   // BFINAL = 1
    mov     w1, #1
    bl      put_bits
    mov     w0, #1                   // BTYPE = 01
    mov     w1, #2
    bl      put_bits
    mov     x24, #0                  // позиция
.Ldf_loop:
    cmp     x24, x23
    b.hs    .Ldf_end
    sub     x9, x23, x24
    cmp     x9, #3
    b.lo    .Ldf_literal
    mov     w0, w24
    bl      chain_find
    adrp    x9, best_len
    add     x9, x9, :lo12:best_len
    ldr     w10, [x9]
    cmp     w10, #3
    b.lo    .Ldf_literal_ins
    cmp     w10, #LAZY_MAX
    b.hs    .Ldf_have_match
    sub     x11, x23, x24
    cmp     x11, #4
    b.lo    .Ldf_have_match
    mov     w25, w10                 // сохранённая длина
    adrp    x9, best_dist
    add     x9, x9, :lo12:best_dist
    ldr     w26, [x9]                // сохранённое расстояние
    add     w0, w24, #1
    bl      chain_find
    adrp    x9, best_len
    add     x9, x9, :lo12:best_len
    ldr     w10, [x9]                // длина на следующей позиции
    str     w25, [x9]
    adrp    x11, best_dist
    add     x11, x11, :lo12:best_dist
    str     w26, [x11]
    cmp     w10, w25
    b.hi    .Ldf_literal_ins         // следующая позиция длиннее: литерал
.Ldf_have_match:
    mov     w0, w24
    bl      chain_insert
    adrp    x9, best_len
    add     x9, x9, :lo12:best_len
    ldr     w0, [x9]
    adrp    x10, best_dist
    add     x10, x10, :lo12:best_dist
    ldr     w1, [x10]
    bl      put_match
    mov     x11, #1                  // позиции внутри совпадения — в цепочки
.Ldf_fill:
    adrp    x9, best_len
    add     x9, x9, :lo12:best_len
    ldr     w10, [x9]
    cmp     x11, x10
    b.hs    .Ldf_fill_done
    add     x12, x24, x11
    sub     x13, x23, x12
    cmp     x13, #3
    b.lo    .Ldf_fill_done
    mov     w0, w12
    bl      chain_insert
    add     x11, x11, #1
    b       .Ldf_fill
.Ldf_fill_done:
    adrp    x9, best_len
    add     x9, x9, :lo12:best_len
    ldr     w10, [x9]
    add     x24, x24, x10
    b       .Ldf_loop
.Ldf_literal_ins:
    mov     w0, w24
    bl      chain_insert
.Ldf_literal:
    ldrb    w0, [x22, x24]
    bl      put_literal
    add     x24, x24, #1
    b       .Ldf_loop
.Ldf_end:
    mov     w0, #256                 // конец блока
    bl      put_literal
    cbz     w21, .Ldf_adler
    strb    w20, [x19]               // остаток бит — в последний байт
    add     x19, x19, #1
.Ldf_adler:
    mov     w0, #1
    mov     x1, x22
    mov     x2, #0
    mov     x3, x23
    bl      adler32_update
    rev     w0, w0                   // трейлер: старшим байтом вперёд
    str     w0, [x19]
    add     x19, x19, #4
    adrp    x9, defl_out_start
    add     x9, x9, :lo12:defl_out_start
    ldr     x10, [x9]
    sub     x0, x19, x10
    ldp     x25, x26, [sp, #80]
    ldp     x23, x24, [sp, #64]
    ldp     x21, x22, [sp, #48]
    ldp     x19, x20, [sp, #32]
    ldp     x29, x30, [sp, #16]
    add     sp, sp, #96
    ret
deflate_fixed_end:

// --- токенизация ---------------------------------------------------------
// lz_tokenize: x0 = данные, x1 = длина, x2 = массив токенов. x0 = сколько
// токенов. Сбрасывает цепочки (первый блок потока).
    .global lz_tokenize
    .global lz_tokenize_end
lz_tokenize:
    stp     x29, x30, [sp, #-16]!
    mov     x4, x0
    mov     x5, x1
    mov     x6, x2
    bl      chain_reset
    mov     x0, x4
    mov     x1, x5
    mov     x2, x6
    mov     w3, #0
    ldp     x29, x30, [sp], #16
    b       lz_token_body
lz_tokenize_end:

// lz_token_body: x0 = данные, x1 = конец блока (абсолютная позиция),
// x2 = массив токенов, w3 = начало блока. Цепочки НЕ сбрасывает: блоки после
// первого продолжают их, поэтому совпадения могут смотреть в прошлые блоки.
    .global lz_token_body
    .global lz_token_body_end
lz_token_body:
    stp     x29, x30, [sp, #-112]!
    stp     x19, x20, [sp, #16]      // битовое состояние вызывающего
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    stp     x25, x26, [sp, #64]
    stp     x27, x28, [sp, #80]      // сохранённые длина/расстояние: их обязан
                                     // пережить вызов chain_find (в x86-64 ядре
                                     // для этого заведены saved_len2/saved_dist2
                                     // в .bss — здесь роль играют callee-saved)
    mov     x22, x0                  // база данных
    mov     x23, x1                  // конец блока
    mov     x24, x2                  // массив токенов
    mov     w25, w3                  // позиция (начало блока)
    mov     x26, #0                  // сколько токенов
.Llzt_loop:
    cmp     x25, x23
    b.hs    .Llzt_done
    sub     x9, x23, x25
    cmp     x9, #3
    b.lo    .Llzt_literal
    mov     w0, w25
    bl      chain_find
    adrp    x9, best_len
    add     x9, x9, :lo12:best_len
    ldr     w10, [x9]
    cmp     w10, #3
    b.lo    .Llzt_lit_ins
    cmp     w10, #LAZY_MAX
    b.hs    .Llzt_match
    sub     x9, x23, x25
    cmp     x9, #4
    b.lo    .Llzt_match
    mov     w27, w10                 // сохранённая длина (callee-saved)
    adrp    x9, best_dist
    add     x9, x9, :lo12:best_dist
    ldr     w28, [x9]                // сохранённое расстояние
    add     w0, w25, #1
    bl      chain_find
    adrp    x9, best_len
    add     x9, x9, :lo12:best_len
    ldr     w13, [x9]
    str     w27, [x9]
    adrp    x10, best_dist
    add     x10, x10, :lo12:best_dist
    str     w28, [x10]
    cmp     w13, w27
    b.hi    .Llzt_lit_ins           // на следующей позиции длиннее
.Llzt_match:
    mov     w0, w25
    bl      chain_insert
    adrp    x9, best_len
    add     x9, x9, :lo12:best_len
    ldr     w10, [x9]
    adrp    x11, best_dist
    add     x11, x11, :lo12:best_dist
    ldr     w12, [x11]
    lsl     w13, w10, #16
    orr     w13, w13, w12
    orr     w13, w13, #0x80000000
    str     w13, [x24, x26, lsl #2]
    add     x26, x26, #1
    mov     x14, #1
.Llzt_fill:
    adrp    x9, best_len
    add     x9, x9, :lo12:best_len
    ldr     w10, [x9]
    cmp     x14, x10
    b.hs    .Llzt_fill_done
    add     x15, x25, x14
    sub     x9, x23, x15
    cmp     x9, #3
    b.lo    .Llzt_fill_done
    mov     w0, w15
    bl      chain_insert
    add     x14, x14, #1
    b       .Llzt_fill
.Llzt_fill_done:
    adrp    x9, best_len
    add     x9, x9, :lo12:best_len
    ldr     w10, [x9]
    add     x25, x25, x10
    b       .Llzt_loop
.Llzt_lit_ins:
    mov     w0, w25
    bl      chain_insert
.Llzt_literal:
    ldrb    w9, [x22, x25]
    str     w9, [x24, x26, lsl #2]
    add     x26, x26, #1
    add     x25, x25, #1
    b       .Llzt_loop
.Llzt_done:
    mov     x0, x26
    ldp     x27, x28, [sp, #80]
    ldp     x25, x26, [sp, #64]
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #112
    ret
lz_token_body_end:

// --- частоты по токенам --------------------------------------------------
// count_tokens: x0 = токены, w1 = сколько; обнуляет freq_lit/freq_dist,
// считает их и суммарные лишние биты, затем freq_lit[256] += 1 (конец блока).
    .global count_tokens
    .global count_tokens_end
count_tokens:
    stp     x29, x30, [sp, #-48]!
    stp     x19, x20, [sp, #16]
    str     x21, [sp, #32]           // x21 — битовое состояние вызывающего
    mov     x19, x0
    mov     w20, w1
    adrp    x1, freq_lit
    add     x1, x1, :lo12:freq_lit
    mov     w3, #LIT_N
.Lct_clear_lit:
    str     wzr, [x1], #4
    subs    w3, w3, #1
    b.ne    .Lct_clear_lit
    adrp    x1, freq_dist
    add     x1, x1, :lo12:freq_dist
    mov     w3, #DIST_N
.Lct_clear_dist:
    str     wzr, [x1], #4
    subs    w3, w3, #1
    b.ne    .Lct_clear_dist
    adrp    x1, extra_bits
    add     x1, x1, :lo12:extra_bits
    str     wzr, [x1]
    mov     x21, #0
.Lct_loop:
    cmp     w21, w20
    b.hs    .Lct_done
    ldr     w10, [x19, x21, lsl #2]
    tst     w10, #0x80000000
    b.ne    .Lct_match
    adrp    x1, freq_lit
    add     x1, x1, :lo12:freq_lit
    ldr     w11, [x1, w10, uxtw #2]
    add     w11, w11, #1
    str     w11, [x1, w10, uxtw #2]
    b       .Lct_next
.Lct_match:
    lsr     w11, w10, #16
    and     w11, w11, #0x7FFF        // длина
    and     w12, w10, #0xFFFF        // расстояние
    adrp    x13, len_base
    add     x13, x13, :lo12:len_base
    mov     w14, #0
.Lct_len:
    ldrh    w15, [x13, w14, uxtw #1]
    cmp     w15, w11
    b.hi    .Lct_len_done
    add     w14, w14, #1
    cmp     w14, #29
    b.lo    .Lct_len
.Lct_len_done:
    sub     w14, w14, #1
    add     w15, w14, #257
    adrp    x16, freq_lit
    add     x16, x16, :lo12:freq_lit
    ldr     w17, [x16, w15, uxtw #2]
    add     w17, w17, #1
    str     w17, [x16, w15, uxtw #2]
    adrp    x13, len_extra
    add     x13, x13, :lo12:len_extra
    ldrb    w15, [x13, w14, uxtw]
    adrp    x16, extra_bits
    add     x16, x16, :lo12:extra_bits
    ldr     w17, [x16]
    add     w17, w17, w15
    str     w17, [x16]
    adrp    x13, dist_base
    add     x13, x13, :lo12:dist_base
    mov     w14, #0
.Lct_dist:
    ldr     w15, [x13, w14, uxtw #2]
    cmp     w15, w12
    b.hi    .Lct_dist_done
    add     w14, w14, #1
    cmp     w14, #30
    b.lo    .Lct_dist
.Lct_dist_done:
    sub     w14, w14, #1
    adrp    x16, freq_dist
    add     x16, x16, :lo12:freq_dist
    ldr     w17, [x16, w14, uxtw #2]
    add     w17, w17, #1
    str     w17, [x16, w14, uxtw #2]
    adrp    x13, dist_extra
    add     x13, x13, :lo12:dist_extra
    ldrb    w15, [x13, w14, uxtw]
    adrp    x16, extra_bits
    add     x16, x16, :lo12:extra_bits
    ldr     w17, [x16]
    add     w17, w17, w15
    str     w17, [x16]
.Lct_next:
    add     x21, x21, #1
    b       .Lct_loop
.Lct_done:
    adrp    x1, freq_lit
    add     x1, x1, :lo12:freq_lit
    ldr     w2, [x1, #1024]          // freq_lit[256] — символ конца блока
    add     w2, w2, #1
    str     w2, [x1, #1024]
    ldr     x21, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #48
    ret
count_tokens_end:

// --- заголовок блока: алфавит кодов длин ---------------------------------
// build_clc: по lens_lit/lens_dist считает hlit (последний ненулевой, не
// меньше 256), hdist (последний ненулевой), частоты значений длин, длины и
// коды алфавита кодов длин (предел CLC_BITS) и hclen в порядке cl_order.
// Порядок передачи длин — huff_cl_order из src/huff.S (в x86-64 это cl_order
// в huff.asm). Стек: 48 байт + x19-x22.
    .global build_clc
    .global build_clc_end
build_clc:
    stp     x29, x30, [sp, #-48]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    adrp    x19, lens_lit
    add     x19, x19, :lo12:lens_lit
    adrp    x20, lens_dist
    add     x20, x20, :lo12:lens_dist
    mov     w9, #285
.Lbc_hlit:
    cmp     w9, #256
    b.ls    .Lbc_hlit_done
    ldrb    w10, [x19, w9, uxtw]
    cbnz    w10, .Lbc_hlit_done
    sub     w9, w9, #1
    b       .Lbc_hlit
.Lbc_hlit_done:
    adrp    x10, hlit
    add     x10, x10, :lo12:hlit
    str     w9, [x10]
    mov     w9, #29
.Lbc_hdist:
    cbz     w9, .Lbc_hdist_done
    ldrb    w11, [x20, w9, uxtw]
    cbnz    w11, .Lbc_hdist_done
    sub     w9, w9, #1
    b       .Lbc_hdist
.Lbc_hdist_done:
    adrp    x10, hdist
    add     x10, x10, :lo12:hdist
    str     w9, [x10]
    adrp    x21, cl_freq
    add     x21, x21, :lo12:cl_freq
    mov     x9, #0
.Lbc_zero:
    cmp     x9, #CLC_N
    b.hs    .Lbc_count_lit
    str     wzr, [x21, x9, lsl #2]
    add     x9, x9, #1
    b       .Lbc_zero
.Lbc_count_lit:
    adrp    x10, hlit
    add     x10, x10, :lo12:hlit
    ldr     w11, [x10]
    mov     w9, #0
.Lbc_cl_loop:
    cmp     w9, w11
    b.hi    .Lbc_cl_done
    ldrb    w12, [x19, w9, uxtw]
    ldr     w13, [x21, w12, uxtw #2]
    add     w13, w13, #1
    str     w13, [x21, w12, uxtw #2]
    add     w9, w9, #1
    b       .Lbc_cl_loop
.Lbc_cl_done:
    adrp    x10, hdist
    add     x10, x10, :lo12:hdist
    ldr     w11, [x10]
    mov     w9, #0
.Lbc_cd_loop:
    cmp     w9, w11
    b.hi    .Lbc_cd_done
    ldrb    w12, [x20, w9, uxtw]
    ldr     w13, [x21, w12, uxtw #2]
    add     w13, w13, #1
    str     w13, [x21, w12, uxtw #2]
    add     w9, w9, #1
    b       .Lbc_cd_loop
.Lbc_cd_done:
    mov     x0, x21                  // cl_freq
    mov     w1, #CLC_N
    mov     w2, #CLC_BITS
    adrp    x3, lens_clc
    add     x3, x3, :lo12:lens_clc
    bl      huff_lengths
    adrp    x0, lens_clc
    add     x0, x0, :lo12:lens_clc
    mov     w1, #CLC_N
    adrp    x2, code_clc
    add     x2, x2, :lo12:code_clc
    adrp    x3, bl_count
    add     x3, x3, :lo12:bl_count
    bl      huff_codes
    adrp    x22, lens_clc
    add     x22, x22, :lo12:lens_clc
    adrp    x21, huff_cl_order
    add     x21, x21, :lo12:huff_cl_order
    mov     w9, #18
.Lbc_hclen:
    cmp     w9, #3
    b.ls    .Lbc_hclen_done
    ldrb    w10, [x21, w9, uxtw]
    ldrb    w11, [x22, w10, uxtw]
    cbnz    w11, .Lbc_hclen_done
    sub     w9, w9, #1
    b       .Lbc_hclen
.Lbc_hclen_done:
    add     w9, w9, #1
    adrp    x10, hclen
    add     x10, x10, :lo12:hclen
    str     w9, [x10]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #48
    ret
build_clc_end:

// --- стоимость блока в битах --------------------------------------------
// cost_fixed: w0 = стоимость фиксированного блока (плюс 3 бита заголовка).
    .global cost_fixed
    .global cost_fixed_end
cost_fixed:
    adrp    x10, freq_lit
    add     x10, x10, :lo12:freq_lit
    adrp    x11, freq_dist
    add     x11, x11, :lo12:freq_dist
    mov     w12, #0
    mov     w13, #0
.Lcfi_lit:
    cmp     w13, #LIT_N
    b.hs    .Lcfi_dist
    ldr     w14, [x10, w13, uxtw #2]
    cbz     w14, .Lcfi_lnext
    mov     w15, #8
    cmp     w13, #143
    b.ls    .Lcfi_len_ok
    mov     w15, #9
    cmp     w13, #255
    b.ls    .Lcfi_len_ok
    mov     w15, #7
    cmp     w13, #279
    b.ls    .Lcfi_len_ok
    mov     w15, #8
.Lcfi_len_ok:
    cmp     w13, #257
    b.lo    .Lcfi_add
    sub     w16, w13, #257
    adrp    x17, len_extra
    add     x17, x17, :lo12:len_extra
    ldrb    w16, [x17, w16, uxtw]
    add     w15, w15, w16
.Lcfi_add:
    mul     w14, w14, w15
    add     w12, w12, w14
.Lcfi_lnext:
    add     w13, w13, #1
    b       .Lcfi_lit
.Lcfi_dist:
    mov     w13, #0
.Lcfi_dloop:
    cmp     w13, #DIST_N
    b.hs    .Lcfi_done
    ldr     w14, [x11, w13, uxtw #2]
    cbz     w14, .Lcfi_dnext
    adrp    x17, dist_extra
    add     x17, x17, :lo12:dist_extra
    ldrb    w15, [x17, w13, uxtw]
    add     w15, w15, #5
    mul     w14, w14, w15
    add     w12, w12, w14
.Lcfi_dnext:
    add     w13, w13, #1
    b       .Lcfi_dloop
.Lcfi_done:
    add     w12, w12, #3
    mov     w0, w12
    ret
cost_fixed_end:

// cost_dynamic: w0 = стоимость динамического блока в битах.
    .global cost_dynamic
    .global cost_dynamic_end
cost_dynamic:
    mov     w12, #0
    adrp    x9, hclen
    add     x9, x9, :lo12:hclen
    ldr     w13, [x9]
    mov     w14, #3
    mul     w13, w13, w14
    add     w13, w13, #17
    add     w12, w12, w13
    adrp    x10, lens_lit
    add     x10, x10, :lo12:lens_lit
    adrp    x11, lens_clc
    add     x11, x11, :lo12:lens_clc
    adrp    x9, hlit
    add     x9, x9, :lo12:hlit
    ldr     w16, [x9]
    mov     w13, #0
.Lcdy_lit:
    cmp     w13, w16
    b.hi    .Lcdy_dist
    ldrb    w14, [x10, w13, uxtw]
    ldrb    w15, [x11, w14, uxtw]
    add     w12, w12, w15
    add     w13, w13, #1
    b       .Lcdy_lit
.Lcdy_dist:
    adrp    x10, lens_dist
    add     x10, x10, :lo12:lens_dist
    adrp    x9, hdist
    add     x9, x9, :lo12:hdist
    ldr     w16, [x9]
    mov     w13, #0
.Lcdy_dloop:
    cmp     w13, w16
    b.hi    .Lcdy_data
    ldrb    w14, [x10, w13, uxtw]
    ldrb    w15, [x11, w14, uxtw]
    add     w12, w12, w15
    add     w13, w13, #1
    b       .Lcdy_dloop
.Lcdy_data:
    adrp    x10, freq_lit
    add     x10, x10, :lo12:freq_lit
    adrp    x11, lens_lit
    add     x11, x11, :lo12:lens_lit
    mov     w13, #0
.Lcdy_sym:
    cmp     w13, #LIT_N
    b.hs    .Lcdy_dsym
    ldr     w14, [x10, w13, uxtw #2]
    cbz     w14, .Lcdy_snext
    ldrb    w15, [x11, w13, uxtw]
    cmp     w13, #257
    b.lo    .Lcdy_sadd
    sub     w16, w13, #257
    adrp    x17, len_extra
    add     x17, x17, :lo12:len_extra
    ldrb    w16, [x17, w16, uxtw]
    add     w15, w15, w16
.Lcdy_sadd:
    mul     w14, w14, w15
    add     w12, w12, w14
.Lcdy_snext:
    add     w13, w13, #1
    b       .Lcdy_sym
.Lcdy_dsym:
    adrp    x10, freq_dist
    add     x10, x10, :lo12:freq_dist
    adrp    x11, lens_dist
    add     x11, x11, :lo12:lens_dist
    mov     w13, #0
.Lcdy_dl:
    cmp     w13, #DIST_N
    b.hs    .Lcdy_done
    ldr     w14, [x10, w13, uxtw #2]
    cbz     w14, .Lcdy_dnext
    ldrb    w15, [x11, w13, uxtw]
    adrp    x17, dist_extra
    add     x17, x17, :lo12:dist_extra
    ldrb    w16, [x17, w13, uxtw]
    add     w15, w15, w16
    mul     w14, w14, w15
    add     w12, w12, w14
.Lcdy_dnext:
    add     w13, w13, #1
    b       .Lcdy_dl
.Lcdy_done:
    mov     w0, w12
    ret
cost_dynamic_end:

// --- вывод блока ---------------------------------------------------------
// emit_block: один блок динамического кода — БЕЗ заголовка zlib и без
// трейлера. Берёт blk_final, hlit/hdist/hclen, lens_*/code_*, tok_buf и
// tok_count из .bss; битовое состояние в x19/x20/x21 (так же, как в x86-64
// ядре, где emit_block читает r12/r13/r14 напрямую). Меняет x0-x17.
    .global emit_block
    .global emit_block_end
emit_block:
    stp     x29, x30, [sp, #-16]!
    adrp    x9, blk_final
    add     x9, x9, :lo12:blk_final
    ldr     w0, [x9]
    mov     w1, #1
    bl      put_bits
    mov     w0, #2                   // BTYPE = 10
    mov     w1, #2
    bl      put_bits
    adrp    x9, hlit
    add     x9, x9, :lo12:hlit
    ldr     w0, [x9]
    sub     w0, w0, #256             // HLIT: число кодов минус 257
    mov     w1, #5
    bl      put_bits
    adrp    x9, hdist
    add     x9, x9, :lo12:hdist
    ldr     w0, [x9]
    mov     w1, #5
    bl      put_bits
    adrp    x9, hclen
    add     x9, x9, :lo12:hclen
    ldr     w0, [x9]
    sub     w0, w0, #4
    mov     w1, #4
    bl      put_bits
    adrp    x10, emit_i
    add     x10, x10, :lo12:emit_i
    str     wzr, [x10]
.Led_clc:
    ldr     w0, [x10]
    adrp    x9, hclen
    add     x9, x9, :lo12:hclen
    ldr     w9, [x9]
    cmp     w0, w9
    b.hs    .Led_lens
    adrp    x9, huff_cl_order
    add     x9, x9, :lo12:huff_cl_order
    ldrb    w9, [x9, w0, uxtw]
    adrp    x11, lens_clc
    add     x11, x11, :lo12:lens_clc
    ldrb    w0, [x11, w9, uxtw]
    mov     w1, #3
    bl      put_bits
    adrp    x10, emit_i
    add     x10, x10, :lo12:emit_i
    ldr     w9, [x10]
    add     w9, w9, #1
    str     w9, [x10]
    b       .Led_clc
.Led_lens:
    adrp    x10, emit_i
    add     x10, x10, :lo12:emit_i
    str     wzr, [x10]
.Led_llen:
    ldr     w0, [x10]
    adrp    x9, hlit
    add     x9, x9, :lo12:hlit
    ldr     w9, [x9]
    cmp     w0, w9
    b.hi    .Led_ldist
    adrp    x11, lens_lit
    add     x11, x11, :lo12:lens_lit
    ldrb    w9, [x11, w0, uxtw]
    adrp    x12, code_clc
    add     x12, x12, :lo12:code_clc
    ldr     w0, [x12, w9, uxtw #2]
    adrp    x11, lens_clc
    add     x11, x11, :lo12:lens_clc
    ldrb    w1, [x11, w9, uxtw]
    bl      put_huff
    adrp    x10, emit_i
    add     x10, x10, :lo12:emit_i
    ldr     w9, [x10]
    add     w9, w9, #1
    str     w9, [x10]
    b       .Led_llen
.Led_ldist:
    adrp    x10, emit_i
    add     x10, x10, :lo12:emit_i
    str     wzr, [x10]
.Led_dlen:
    ldr     w0, [x10]
    adrp    x9, hdist
    add     x9, x9, :lo12:hdist
    ldr     w9, [x9]
    cmp     w0, w9
    b.hi    .Led_tok_start
    adrp    x11, lens_dist
    add     x11, x11, :lo12:lens_dist
    ldrb    w9, [x11, w0, uxtw]
    adrp    x12, code_clc
    add     x12, x12, :lo12:code_clc
    ldr     w0, [x12, w9, uxtw #2]
    adrp    x11, lens_clc
    add     x11, x11, :lo12:lens_clc
    ldrb    w1, [x11, w9, uxtw]
    bl      put_huff
    adrp    x10, emit_i
    add     x10, x10, :lo12:emit_i
    ldr     w9, [x10]
    add     w9, w9, #1
    str     w9, [x10]
    b       .Led_dlen
.Led_tok_start:
    adrp    x10, emit_i
    add     x10, x10, :lo12:emit_i
    str     wzr, [x10]
.Led_tok:
    ldr     w0, [x10]
    adrp    x9, tok_count
    add     x9, x9, :lo12:tok_count
    ldr     w9, [x9]
    cmp     w0, w9
    b.hs    .Led_eob
    adrp    x11, tok_buf
    add     x11, x11, :lo12:tok_buf
    ldr     w9, [x11, w0, uxtw #2]
    tst     w9, #0x80000000
    b.ne    .Led_match
    adrp    x11, code_lit
    add     x11, x11, :lo12:code_lit
    ldr     w0, [x11, w9, uxtw #2]
    adrp    x12, lens_lit
    add     x12, x12, :lo12:lens_lit
    ldrb    w1, [x12, w9, uxtw]
    bl      put_huff
    adrp    x10, emit_i
    add     x10, x10, :lo12:emit_i
    ldr     w9, [x10]
    add     w9, w9, #1
    str     w9, [x10]
    b       .Led_tok
.Led_match:
    lsr     w13, w9, #16
    and     w13, w13, #0x7FFF       // длина
    and     w14, w9, #0xFFFF        // расстояние
    adrp    x10, emit_len
    add     x10, x10, :lo12:emit_len
    str     w13, [x10]
    adrp    x10, emit_dist
    add     x10, x10, :lo12:emit_dist
    str     w14, [x10]
    adrp    x11, len_base
    add     x11, x11, :lo12:len_base
    mov     w15, #0
.Led_ml:
    ldrh    w16, [x11, w15, uxtw #1]
    cmp     w16, w13
    b.hi    .Led_ml_done
    add     w15, w15, #1
    cmp     w15, #29
    b.lo    .Led_ml
.Led_ml_done:
    sub     w15, w15, #1
    adrp    x10, emit_idx
    add     x10, x10, :lo12:emit_idx
    str     w15, [x10]
    add     w17, w15, #257
    adrp    x11, code_lit
    add     x11, x11, :lo12:code_lit
    ldr     w0, [x11, w17, uxtw #2]
    adrp    x12, lens_lit
    add     x12, x12, :lo12:lens_lit
    ldrb    w1, [x12, w17, uxtw]
    bl      put_huff
    adrp    x10, emit_idx
    add     x10, x10, :lo12:emit_idx
    ldr     w15, [x10]
    adrp    x11, len_extra
    add     x11, x11, :lo12:len_extra
    ldrb    w1, [x11, w15, uxtw]
    cbz     w1, .Led_dist_code
    adrp    x11, len_base
    add     x11, x11, :lo12:len_base
    ldrh    w16, [x11, w15, uxtw #1]
    adrp    x10, emit_len
    add     x10, x10, :lo12:emit_len
    ldr     w0, [x10]
    sub     w0, w0, w16
    bl      put_bits
.Led_dist_code:
    adrp    x10, emit_dist
    add     x10, x10, :lo12:emit_dist
    ldr     w14, [x10]
    adrp    x11, dist_base
    add     x11, x11, :lo12:dist_base
    mov     w15, #0
.Led_md:
    ldr     w16, [x11, w15, uxtw #2]
    cmp     w16, w14
    b.hi    .Led_md_done
    add     w15, w15, #1
    cmp     w15, #30
    b.lo    .Led_md
.Led_md_done:
    sub     w15, w15, #1
    adrp    x10, emit_idx
    add     x10, x10, :lo12:emit_idx
    str     w15, [x10]
    adrp    x11, code_dist
    add     x11, x11, :lo12:code_dist
    ldr     w0, [x11, w15, uxtw #2]
    adrp    x12, lens_dist
    add     x12, x12, :lo12:lens_dist
    ldrb    w1, [x12, w15, uxtw]
    bl      put_huff
    adrp    x10, emit_idx
    add     x10, x10, :lo12:emit_idx
    ldr     w15, [x10]
    adrp    x11, dist_extra
    add     x11, x11, :lo12:dist_extra
    ldrb    w1, [x11, w15, uxtw]
    cbz     w1, .Led_next
    adrp    x11, dist_base
    add     x11, x11, :lo12:dist_base
    ldr     w16, [x11, w15, uxtw #2]
    adrp    x10, emit_dist
    add     x10, x10, :lo12:emit_dist
    ldr     w0, [x10]
    sub     w0, w0, w16
    bl      put_bits
.Led_next:
    adrp    x10, emit_i
    add     x10, x10, :lo12:emit_i
    ldr     w9, [x10]
    add     w9, w9, #1
    str     w9, [x10]
    b       .Led_tok
.Led_eob:
    adrp    x11, code_lit
    add     x11, x11, :lo12:code_lit
    ldr     w0, [x11, #1024]         // код символа конца блока (256 * 4)
    adrp    x12, lens_lit
    add     x12, x12, :lo12:lens_lit
    ldrb    w1, [x12, #256]
    bl      put_huff
    ldp     x29, x30, [sp], #16
    ret
emit_block_end:

// emit_dynamic: x0 = данные, x1 = длина, x2 = буфер. x0 = число байт.
// Заголовок zlib, ОДИН динамический блок (blk_final = 1), остаток бит,
// трейлер Adler-32.
    .global emit_dynamic
    .global emit_dynamic_end
emit_dynamic:
    stp     x29, x30, [sp, #-64]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    mov     x22, x0
    mov     x23, x1
    mov     x19, x2
    mov     x20, #0
    mov     x21, #0
    adrp    x9, defl_out_start
    add     x9, x9, :lo12:defl_out_start
    str     x2, [x9]
    mov     w9, #0x78
    strb    w9, [x19]
    mov     w9, #0x01
    strb    w9, [x19, #1]
    add     x19, x19, #2
    adrp    x9, blk_final
    add     x9, x9, :lo12:blk_final
    mov     w10, #1
    str     w10, [x9]
    bl      emit_block
    cbz     w21, .Ledyn_no_pad
    strb    w20, [x19]               // остаток бит — в последний байт
    add     x19, x19, #1
.Ledyn_no_pad:
    mov     w0, #1
    mov     x1, x22
    mov     x2, #0
    mov     x3, x23
    bl      adler32_update
    rev     w0, w0
    str     w0, [x19]
    add     x19, x19, #4
    adrp    x9, defl_out_start
    add     x9, x9, :lo12:defl_out_start
    ldr     x10, [x9]
    sub     x0, x19, x10
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #64
    ret
emit_dynamic_end:

// --- несколько блоков ----------------------------------------------------
// deflate_multi: x0 = данные, x1 = длина, x2 = буфер, w3 = предел блока.
// Один заголовок zlib, дальше блоки по пределу; цепочки LZ77 сбрасываются
// один раз, поэтому совпадения могут смотреть в прошлые блоки. Трейлер —
// общий, в конце. Меняет x0-x18, держит x19-x28 (x22/x23 — база и конец
// данных для цепочек, x24 — позиция).
    .global deflate_multi
    .global deflate_multi_end
deflate_multi:
    stp     x29, x30, [sp, #-96]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    stp     x23, x24, [sp, #48]
    stp     x25, x26, [sp, #64]
    stp     x27, x28, [sp, #80]
    mov     x22, x0
    mov     x23, x1
    mov     x19, x2
    mov     x20, #0
    mov     x21, #0
    adrp    x9, blk_limit
    add     x9, x9, :lo12:blk_limit
    str     w3, [x9]
    adrp    x9, defl_out_start
    add     x9, x9, :lo12:defl_out_start
    str     x2, [x9]
    mov     w9, #0x78
    strb    w9, [x19]
    mov     w9, #0x01
    strb    w9, [x19, #1]
    add     x19, x19, #2
    bl      chain_reset
    mov     x24, #0
    adrp    x9, blk_final
    add     x9, x9, :lo12:blk_final
    str     wzr, [x9]
    cbnz    x23, .Ldm_loop
    // пустые данные: один последний блок фиксированного кода с концом блока
    mov     w0, #1
    mov     w1, #1
    bl      put_bits
    mov     w0, #1
    mov     w1, #2
    bl      put_bits
    mov     w0, #256
    bl      put_literal
    b       .Ldm_tail
.Ldm_loop:
    sub     x9, x23, x24
    cbz     x9, .Ldm_tail
    adrp    x10, blk_limit
    add     x10, x10, :lo12:blk_limit
    ldr     w10, [x10]
    cmp     x9, x10
    b.ls    .Ldm_chunk
    mov     x9, x10                  // блок не длиннее предела
.Ldm_chunk:
    adrp    x10, blk_size
    add     x10, x10, :lo12:blk_size
    str     w9, [x10]
    add     x11, x24, x9
    cmp     x11, x23
    b.lo    .Ldm_not_last
    adrp    x11, blk_final
    add     x11, x11, :lo12:blk_final
    mov     w12, #1
    str     w12, [x11]
.Ldm_not_last:
    mov     x0, x22
    add     x1, x24, x9              // конец блока
    adrp    x2, tok_buf
    add     x2, x2, :lo12:tok_buf
    mov     w3, w24                  // начало блока
    bl      lz_token_body
    adrp    x9, tok_count
    add     x9, x9, :lo12:tok_count
    str     w0, [x9]
    adrp    x0, tok_buf
    add     x0, x0, :lo12:tok_buf
    ldr     w1, [x9]
    bl      count_tokens
    adrp    x0, freq_lit
    add     x0, x0, :lo12:freq_lit
    mov     w1, #LIT_N
    mov     w2, #MAX_BITS
    adrp    x3, lens_lit
    add     x3, x3, :lo12:lens_lit
    bl      huff_lengths
    adrp    x0, lens_lit
    add     x0, x0, :lo12:lens_lit
    mov     w1, #LIT_N
    adrp    x2, code_lit
    add     x2, x2, :lo12:code_lit
    adrp    x3, bl_count
    add     x3, x3, :lo12:bl_count
    bl      huff_codes
    adrp    x0, freq_dist
    add     x0, x0, :lo12:freq_dist
    mov     w1, #DIST_N
    mov     w2, #MAX_BITS
    adrp    x3, lens_dist
    add     x3, x3, :lo12:lens_dist
    bl      huff_lengths
    adrp    x0, lens_dist
    add     x0, x0, :lo12:lens_dist
    mov     w1, #DIST_N
    adrp    x2, code_dist
    add     x2, x2, :lo12:code_dist
    adrp    x3, bl_count
    add     x3, x3, :lo12:bl_count
    bl      huff_codes
    bl      build_clc
    bl      emit_block
    adrp    x10, blk_size
    add     x10, x10, :lo12:blk_size
    ldr     w10, [x10]
    add     x24, x24, x10
    b       .Ldm_loop
.Ldm_tail:
    cbz     w21, .Ldm_adler
    strb    w20, [x19]
    add     x19, x19, #1
.Ldm_adler:
    mov     w0, #1
    mov     x1, x22
    mov     x2, #0
    mov     x3, x23
    bl      adler32_update
    rev     w0, w0
    str     w0, [x19]
    add     x19, x19, #4
    adrp    x9, defl_out_start
    add     x9, x9, :lo12:defl_out_start
    ldr     x10, [x9]
    sub     x0, x19, x10
    ldp     x27, x28, [sp, #80]
    ldp     x25, x26, [sp, #64]
    ldp     x23, x24, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #96
    ret
deflate_multi_end:

// --- выбор блока: динамический, если короче фиксированного --------------
// deflate_dyn: предел блока TOK_MAX (262144) — так же, как в x86-64 ядре.
    .global deflate_dyn
    .global deflate_dyn_end
deflate_dyn:
    mov     w3, #TOK_MAX
    b       deflate_dyn_lim
deflate_dyn_end:

// deflate_dyn_lim: x0 = данные, x1 = длина, x2 = буфер, w3 = предел блока.
    .global deflate_dyn_lim
    .global deflate_dyn_lim_end
deflate_dyn_lim:
    stp     x29, x30, [sp, #-64]!
    stp     x19, x20, [sp, #16]
    stp     x21, x22, [sp, #32]
    str     x23, [sp, #48]           // x23 — конец данных, её читают цепочки
    mov     x22, x0
    mov     x23, x1
    mov     x19, x2
    mov     w21, w3                  // предел (нули в старших битах)
    cbz     x23, .Ldd_fixed
    cmp     x23, x21
    b.ls    .Ldd_single
    mov     x0, x22                  // крупные данные: несколько блоков
    mov     x1, x23
    mov     x2, x19
    mov     w3, w21
    bl      deflate_multi
    b       .Ldd_ret
.Ldd_single:
    mov     x0, x22
    mov     x1, x23
    adrp    x2, tok_buf
    add     x2, x2, :lo12:tok_buf
    bl      lz_tokenize
    adrp    x9, tok_count
    add     x9, x9, :lo12:tok_count
    str     w0, [x9]
    cbz     w0, .Ldd_fixed
    adrp    x0, tok_buf
    add     x0, x0, :lo12:tok_buf
    ldr     w1, [x9]
    bl      count_tokens
    adrp    x0, freq_lit
    add     x0, x0, :lo12:freq_lit
    mov     w1, #LIT_N
    mov     w2, #MAX_BITS
    adrp    x3, lens_lit
    add     x3, x3, :lo12:lens_lit
    bl      huff_lengths
    adrp    x0, lens_lit
    add     x0, x0, :lo12:lens_lit
    mov     w1, #LIT_N
    adrp    x2, code_lit
    add     x2, x2, :lo12:code_lit
    adrp    x3, bl_count
    add     x3, x3, :lo12:bl_count
    bl      huff_codes
    adrp    x0, freq_dist
    add     x0, x0, :lo12:freq_dist
    mov     w1, #DIST_N
    mov     w2, #MAX_BITS
    adrp    x3, lens_dist
    add     x3, x3, :lo12:lens_dist
    bl      huff_lengths
    adrp    x0, lens_dist
    add     x0, x0, :lo12:lens_dist
    mov     w1, #DIST_N
    adrp    x2, code_dist
    add     x2, x2, :lo12:code_dist
    adrp    x3, bl_count
    add     x3, x3, :lo12:bl_count
    bl      huff_codes
    bl      build_clc
    bl      cost_fixed
    adrp    x9, cost_fix
    add     x9, x9, :lo12:cost_fix
    str     w0, [x9]
    bl      cost_dynamic
    adrp    x9, cost_fix
    add     x9, x9, :lo12:cost_fix
    ldr     w9, [x9]
    cmp     w0, w9
    b.hs    .Ldd_fixed
    mov     x0, x22
    mov     x1, x23
    mov     x2, x19
    bl      emit_dynamic
    b       .Ldd_ret
.Ldd_fixed:
    mov     x0, x22
    mov     x1, x23
    mov     x2, x19
    bl      deflate_fixed
.Ldd_ret:
    ldr     x23, [sp, #48]
    ldp     x21, x22, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #64
    ret
deflate_dyn_lim_end:

    .section .note.GNU-stack,"",%progbits
