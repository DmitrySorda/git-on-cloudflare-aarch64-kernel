// Харнесс Хаффмана для AArch64: без libc, только write/exit.
// Векторы — build/vectors_huff.inc (запись 80 байт):
//   .quad частости, n, предел, длины, коды, символы, число символов, поток,
//         длина потока, максимальная длина.
//
// На каждый случай четыре проверки:
//   1. huff_lengths возвращает ожидаемую максимальную длину;
//   2. длины, которые она записала, совпадают с эталоном;
//   3. huff_codes по этим длинам даёт ожидаемые канонические коды (для символов
//      с нулевой длиной кода нет — их пропускаем, как и x86-64 ядро, которое
//      для них ничего не пишет);
//   4. битовый поток из векторов РАЗБИРАЕТСЯ построенной таблицей: декодер
//      харнесса (не ядро) читает биты и ищет пару (длина, код) в таблице,
//      собранной ядром, и сверяет получившиеся символы с эталонными.
//
// Код выхода = число провалов (0 — всё совпало). Таблица и счётчики живут в
// callee-saved (x19-x28): попутно проверяется, что функции их не портят.

    .include "tests/harness_util.inc"

    .text
    .global _start
_start:
    mov     x22, #0                  // провалы
    mov     x23, #0                  // сколько проверок прогнано
    adrp    x19, huff_tab
    add     x19, x19, :lo12:huff_tab
    adrp    x20, huff_count
    add     x20, x20, :lo12:huff_count
    ldr     x20, [x20]
    adrp    x26, lens_buf
    add     x26, x26, :lo12:lens_buf
    adrp    x27, codes_buf
    add     x27, x27, :lo12:codes_buf
    adrp    x28, blcount_buf
    add     x28, x28, :lo12:blcount_buf
    mov     x21, #0

.Lnext:
    cmp     x21, x20
    b.hs    .Lreport
    mov     x24, #80                 // запись таблицы
    mul     x24, x21, x24
    add     x24, x19, x24
    ldr     x25, [x24, #0]           // частоты

    // --- 1. huff_lengths: максимальная длина ---
    mov     x0, x25
    ldr     w1, [x24, #8]
    ldr     w2, [x24, #16]
    mov     x3, x26
    bl      huff_lengths
    add     x23, x23, #1
    ldr     x9, [x24, #72]
    cmp     x0, x9
    b.eq    .Lp1_ok
    add     x22, x22, #1
.Lp1_ok:

    // --- 2. длины символов ---
    add     x23, x23, #1
    ldr     x9, [x24, #8]            // n
    ldr     x10, [x24, #24]          // эталонные длины
    mov     x11, #0
.Llens_cmp:
    cmp     x11, x9
    b.hs    .Llens_ok
    ldrb    w12, [x26, x11]
    ldrb    w13, [x10, x11]
    cmp     w12, w13
    b.ne    .Llens_fail
    add     x11, x11, #1
    b       .Llens_cmp
.Llens_fail:
    add     x22, x22, #1
.Llens_ok:

    // --- 3. канонические коды ---
    mov     x0, x26
    ldr     w1, [x24, #8]
    mov     x2, x27
    mov     x3, x28
    bl      huff_codes
    add     x23, x23, #1
    ldr     x9, [x24, #8]
    ldr     x10, [x24, #32]          // эталонные коды
    mov     x11, #0
.Lcodes_cmp:
    cmp     x11, x9
    b.hs    .Lcodes_ok
    ldrb    w12, [x26, x11]          // длина символа
    cbz     w12, .Lcodes_next        // нулевая длина: кода нет
    ldr     w12, [x27, x11, lsl #2]
    ldr     w13, [x10, x11, lsl #2]
    cmp     w12, w13
    b.ne    .Lcodes_fail
.Lcodes_next:
    add     x11, x11, #1
    b       .Lcodes_cmp
.Lcodes_fail:
    add     x22, x22, #1
.Lcodes_ok:

    // --- 4. разбор битового потока построенной таблицей ---
    ldr     x0, [x24, #56]           // битовый поток
    ldr     x1, [x24, #64]           // его длина в байтах
    ldr     x2, [x24, #40]           // эталонные символы
    ldr     x3, [x24, #48]           // сколько символов
    mov     x4, x26                  // длины от ядра
    mov     x5, x27                  // коды от ядра
    ldr     x6, [x24, #8]            // n
    bl      .Ldecode
    add     x23, x23, #1
    cbnz    w0, .Ldec_ok
    add     x22, x22, #1
.Ldec_ok:

    add     x21, x21, #1
    b       .Lnext

// .Ldecode: x0 = поток, x1 = длина в байтах, x2 = эталонные символы,
// x3 = сколько, x4 = длины, x5 = коды, x6 = число символов.
// w0 = 1 — разбор совпал, 0 — нет. Меняет x0-x15.
.Ldecode:
    mov     x7, #0                   // битовая позиция
    lsl     x11, x1, #3              // сколько бит всего
    mov     w8, #0                   // накопленный код
    mov     w9, #0                   // длина кода
    mov     w10, #0                  // сколько символов разобрано
.Ldec_outer:
    cmp     w10, w3
    b.hs    .Ldec_yes
.Ldec_bit:
    cmp     x7, x11
    b.hs    .Ldec_no                 // поток кончился раньше символов
    lsr     x12, x7, #3
    and     w13, w7, #7
    ldrb    w14, [x0, x12]
    mov     w15, #7
    sub     w15, w15, w13
    lsr     w14, w14, w15
    and     w14, w14, #1
    add     x7, x7, #1
    lsl     w8, w8, #1
    orr     w8, w8, w14
    add     w9, w9, #1
    cmp     w9, #15
    b.hi    .Ldec_no                 // код длиннее предела
    mov     x13, #0
.Ldec_scan:
    cmp     w13, w6
    b.hs    .Ldec_bit                // не нашли — берём следующий бит
    ldrb    w14, [x4, x13]
    cmp     w14, w9
    b.ne    .Ldec_snext
    ldr     w14, [x5, x13, lsl #2]
    cmp     w14, w8
    b.ne    .Ldec_snext
    ldr     w14, [x2, w10, uxtw #2]  // какой символ ожидался
    cmp     w14, w13
    b.ne    .Ldec_no
    add     w10, w10, #1
    mov     w8, #0
    mov     w9, #0
    b       .Ldec_outer
.Ldec_snext:
    add     x13, x13, #1
    b       .Ldec_scan
.Ldec_yes:
    mov     w0, #1
    ret
.Ldec_no:
    mov     w0, #0
    ret

.Lreport:
    cbz     x22, .Lpass
    adrp    x1, msg_fail
    add     x1, x1, :lo12:msg_fail
    mov     x2, #msg_fail_len
    bl      hw_print_str
    mov     x0, x22
    bl      hw_print_u64
    adrp    x1, msg_nl
    add     x1, x1, :lo12:msg_nl
    mov     x2, #1
    bl      hw_print_str
    mov     x0, x22
    bl      hw_exit
.Lpass:
    adrp    x1, msg_pass
    add     x1, x1, :lo12:msg_pass
    mov     x2, #msg_pass_len
    bl      hw_print_str
    mov     x0, x23
    bl      hw_print_u64
    adrp    x1, msg_nl
    add     x1, x1, :lo12:msg_nl
    mov     x2, #1
    bl      hw_print_str
    mov     x0, #0
    bl      hw_exit

    .section .rodata
msg_pass:  .ascii "huff: PASS, случаев: "
    .set msg_pass_len, . - msg_pass
msg_fail:  .ascii "huff: FAIL, провалов: "
    .set msg_fail_len, . - msg_fail
msg_nl:    .ascii "\n"

    .section .bss
    .balign 8
lens_buf:    .space 512
codes_buf:   .space 2048
blcount_buf: .space 256

    .section .note.GNU-stack,"",%progbits

    .include "build/vectors_huff.inc"
