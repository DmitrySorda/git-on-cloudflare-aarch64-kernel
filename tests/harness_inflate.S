// Харнесс разжатия (inflate) для AArch64: без libc, только write/exit.
// Векторы — build/vectors_inflate.inc (запись 96 байт, 12 quad):
//   поток, длина потока, ожидаемый вывод, его длина, ожидаемый код возврата,
//   ожидаемый inf_err, вместимость для inflate_lim, ожидаемый код lim,
//   ожидаемый inf_err lim, сколько байт lim обязан записать (0xFFFFFFFF —
//   не сверять), сколько байт сверять у inflate (0 — только инварианты).
//
// На каждый случай до двух прогонов:
//   1. inflate(поток, длина, буфер) — сверка кода возврата и inf_err, а у
//      годных потоков ещё и байт вывода (эталон пришёл из zlib);
//   2. inflate_lim(поток, длина, буфер, вместимость) — если в записи задана
//      вместимость: сверка -2/inf_err 9 и, где предсказуемо, числа записанных
//      байт (предел проверяется ДО записи, поэтому при -2 вывода меньше).
//
// Ожидаемый код возврата 0x7FFFFFFF (фаззинг) означает «поведение не
// предсказывается»: проверяются только инварианты
//   rv >= 0  => inf_err == 0
//   rv == -1 => inf_err в 1..8
//   rv == -2 => inf_err == 9
// Точное согласие/отказ с x86-64 ядром на этих же потоках проверяет
// make diff-x86 (там же сверяются и байты частичного вывода).
//
// Код выхода = число провалов (0 — всё совпало). Таблицы и счётчики живут в
// callee-saved (x19-x28): попутно проверяется, что функции их не портят.

    .include "tests/harness_util.inc"

    .equ RV_UNKNOWN, 0x7FFFFFFF
    .equ NO_CHECK,   0xFFFFFFFF

    .text
    .global _start
_start:
    mov     x22, #0                  // провалы
    mov     x23, #0                  // сколько проверок прогнано
    adrp    x19, inf_tab
    add     x19, x19, :lo12:inf_tab
    adrp    x20, inf_count
    add     x20, x20, :lo12:inf_count
    ldr     x20, [x20]
    mov     x21, #0

.Lnext:
    cmp     x21, x20
    b.hs    .Lreport
    mov     x24, #96
    mul     x24, x21, x24
    add     x24, x19, x24
    ldr     x25, [x24, #0]           // поток
    ldr     x26, [x24, #8]           // его длина
    ldr     x27, [x24, #16]          // ожидаемый вывод
    ldr     x28, [x24, #24]          // его длина

    // --- 1. inflate ---
    mov     x0, x25
    mov     x1, x26
    adrp    x2, out_buf
    add     x2, x2, :lo12:out_buf
    bl      inflate
    bl      .Lcheck_plain

    // --- 2. inflate_lim (если задана вместимость) ---
    ldr     x9, [x24, #48]
    cbz     x9, .Lnext_case
    mov     x0, x25
    mov     x1, x26
    adrp    x2, out_buf
    add     x2, x2, :lo12:out_buf
    mov     w3, w9
    bl      inflate_lim
    bl      .Lcheck_lim

.Lnext_case:
    add     x21, x21, #1
    b       .Lnext

// .Lcheck_plain: x0 = код возврата от inflate; x24 = запись таблицы.
// Ожидания — в записи, фактические inf_err читаются из .bss.
.Lcheck_plain:
    stp     x29, x30, [sp, #-32]!
    str     x19, [sp, #16]
    mov     x10, x0                  // код возврата
    add     x23, x23, #1
    adrp    x0, inf_err
    add     x0, x0, :lo12:inf_err
    ldr     w11, [x0]                // фактический inf_err
    ldr     x12, [x24, #32]          // ожидаемый код возврата
    mov     x13, #RV_UNKNOWN
    cmp     x12, x13
    b.eq    .Lcp_invariant
    // ожидание известно — сверяем и код, и inf_err
    cmp     x10, x12
    b.ne    .Lcp_fail
    ldr     w13, [x24, #40]
    cmp     w11, w13
    b.ne    .Lcp_fail
    b       .Lcp_bytes
.Lcp_invariant:
    cmp     x10, #0
    b.lt    .Lcp_neg
    cbnz    w11, .Lcp_fail           // rv >= 0, а ошибка есть
    b       .Lcp_done
.Lcp_neg:
    mov     x13, #-1
    cmp     x10, x13
    b.ne    .Lcp_neg2
    cmp     w11, #1
    b.lo    .Lcp_fail
    cmp     w11, #8
    b.hi    .Lcp_fail
    b       .Lcp_done
.Lcp_neg2:
    mov     x13, #-2
    cmp     x10, x13
    b.ne    .Lcp_fail
    cmp     w11, #9
    b.ne    .Lcp_fail
    b       .Lcp_done
.Lcp_fail:
    add     x22, x22, #1
    b       .Lcp_done
.Lcp_bytes:
    // у годного потока сверяем байты вывода
    cmp     x10, #0
    b.lt    .Lcp_done
    ldr     x13, [x24, #80]          // сколько байт сверять
    cbz     x13, .Lcp_done
    add     x23, x23, #1
    ldr     x14, [x24, #24]
    cmp     x13, x14
    b.hi    .Lcp_toolong
    adrp    x15, out_buf
    add     x15, x15, :lo12:out_buf
    mov     x16, #0
.Lcp_bloop:
    cmp     x16, x13
    b.hs    .Lcp_done
    ldrb    w17, [x15, x16]
    ldrb    w0, [x27, x16]
    cmp     w17, w0
    b.ne    .Lcp_toolong
    add     x16, x16, #1
    b       .Lcp_bloop
.Lcp_toolong:
    add     x22, x22, #1
.Lcp_done:
    ldr     x19, [sp, #16]
    ldp     x29, x30, [sp], #32
    ret

// .Lcheck_lim: x0 = код возврата от inflate_lim.
.Lcheck_lim:
    stp     x29, x30, [sp, #-32]!
    str     x19, [sp, #16]
    mov     x10, x0
    add     x23, x23, #1
    ldr     x12, [x24, #56]          // ожидаемый код lim
    cmp     x10, x12
    b.ne    .Lck_fail
    adrp    x0, inf_err
    add     x0, x0, :lo12:inf_err
    ldr     w11, [x0]
    ldr     w13, [x24, #64]
    cmp     w11, w13
    b.ne    .Lck_fail
    // сколько байт записано: считаем по out_buf..inf_out
    adrp    x0, inf_out
    add     x0, x0, :lo12:inf_out
    ldr     x14, [x0]
    adrp    x15, out_buf
    add     x15, x15, :lo12:out_buf
    sub     x14, x14, x15            // фактическая длина вывода
    ldr     x13, [x24, #72]          // ожидаемая длина (или NO_CHECK)
    mov     x16, #NO_CHECK
    cmp     x13, x16
    b.eq    .Lck_done
    add     x23, x23, #1
    cmp     x14, x13
    b.ne    .Lck_fail
    // и байты ожидаемого префикса
    mov     x16, #0
.Lck_bloop:
    cmp     x16, x13
    b.hs    .Lck_done
    ldrb    w17, [x15, x16]
    ldrb    w0, [x27, x16]
    cmp     w17, w0
    b.ne    .Lck_fail
    add     x16, x16, #1
    b       .Lck_bloop
.Lck_fail:
    add     x22, x22, #1
.Lck_done:
    ldr     x19, [sp, #16]
    ldp     x29, x30, [sp], #32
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
msg_pass:  .ascii "inflate: PASS, случаев: "
    .set msg_pass_len, . - msg_pass
msg_fail:  .ascii "inflate: FAIL, провалов: "
    .set msg_fail_len, . - msg_fail
msg_nl:    .ascii "\n"

    .section .bss
    .balign 8
out_buf: .space 140000               // вывод разжатия (вход до 65536)

    .section .note.GNU-stack,"",%progbits

    .include "build/vectors_inflate.inc"
