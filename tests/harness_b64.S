// Харнесс base64 для AArch64: без libc, только write/exit (Linux syscalls).
// Векторы — build/vectors_b64.inc:
//   dec_tab:  .quad in_ptr, in_len, exp_len (-1 = отказ), exp_ptr;
//   enc_tab:  .quad in_ptr, in_len, exp_chars, exp_ptr;
//   rt_lens:  длины для проверки «кодировать -> декодировать = исходное».
// Код выхода = число провалов (0 — всё совпало). Эталоны и рабочие буферы
// держим в callee-saved — попутно проверяем, что функции их не портят.

    .include "tests/harness_util.inc"

    .text
    .global _start
_start:
    adrp    x26, b64_decbuf          // рабочие буферы — в callee-saved
    add     x26, x26, :lo12:b64_decbuf
    adrp    x27, b64_encbuf
    add     x27, x27, :lo12:b64_encbuf
    mov     x22, #0                  // провалы
    mov     x28, #0                  // сколько случаев прогнано

// --- 1. Декодер: длина результата и байты -------------------------------
    adrp    x19, dec_tab
    add     x19, x19, :lo12:dec_tab
    adrp    x20, dec_count
    add     x20, x20, :lo12:dec_count
    ldr     x20, [x20]
    mov     x21, #0
.Ld_next:
    cmp     x21, x20
    b.hs    .Ld_done
    lsl     x23, x21, #5             // запись 32 байта
    add     x23, x19, x23
    ldr     x24, [x23, #16]          // ожидаемая длина (-1 = отказ)
    ldr     x25, [x23, #24]          // ожидаемые байты
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    mov     x2, x26
    bl      b64_decode
    add     x28, x28, #1
    cmp     x0, x24
    b.ne    .Ld_fail
    cmp     x24, #0
    b.lt    .Ld_adv                  // отказ: байты не сравниваем
    mov     x6, #0
.Ld_cmp:
    cmp     x6, x24
    b.hs    .Ld_adv
    ldrb    w7, [x25, x6]
    ldrb    w8, [x26, x6]
    cmp     w7, w8
    b.ne    .Ld_fail
    add     x6, x6, #1
    b       .Ld_cmp
.Ld_fail:
    add     x22, x22, #1
.Ld_adv:
    add     x21, x21, #1
    b       .Ld_next
.Ld_done:

// --- 2. Кодировщик: число символов и байты ------------------------------
    adrp    x19, enc_tab
    add     x19, x19, :lo12:enc_tab
    adrp    x20, enc_count
    add     x20, x20, :lo12:enc_count
    ldr     x20, [x20]
    mov     x21, #0
.Le_next:
    cmp     x21, x20
    b.hs    .Le_done
    lsl     x23, x21, #5
    add     x23, x19, x23
    ldr     x24, [x23, #16]          // ожидаемое число символов
    ldr     x25, [x23, #24]          // ожидаемая строка
    ldr     x0, [x23, #0]
    ldr     x1, [x23, #8]
    mov     x2, x27
    bl      b64_encode
    add     x28, x28, #1
    cmp     x0, x24
    b.ne    .Le_fail
    mov     x6, #0
.Le_cmp:
    cmp     x6, x24
    b.hs    .Le_adv
    ldrb    w7, [x25, x6]
    ldrb    w8, [x27, x6]
    cmp     w7, w8
    b.ne    .Le_fail
    add     x6, x6, #1
    b       .Le_cmp
.Le_fail:
    add     x22, x22, #1
.Le_adv:
    add     x21, x21, #1
    b       .Le_next
.Le_done:

// --- 3. Круговой рейс: encode -> decode === исходные байты ---------------
    adrp    x19, rt_lens
    add     x19, x19, :lo12:rt_lens
    adrp    x20, rt_count
    add     x20, x20, :lo12:rt_count
    ldr     x20, [x20]
    adrp    x25, rt_blob
    add     x25, x25, :lo12:rt_blob
    mov     x21, #0
.Lr_next:
    cmp     x21, x20
    b.hs    .Lr_done
    ldr     x24, [x19, x21, lsl #3]  // длина префикса
    mov     x0, x25
    mov     x1, x24
    mov     x2, x27
    bl      b64_encode
    add     x28, x28, #1
    add     x6, x24, #2              // ожидание: 4*((n+2)/3)
    mov     x7, #3
    udiv    x6, x6, x7
    lsl     x6, x6, #2
    cmp     x0, x6
    b.ne    .Lr_fail
    mov     x0, x27
    mov     x1, x6
    mov     x2, x26
    bl      b64_decode
    add     x28, x28, #1
    cmp     x0, x24
    b.ne    .Lr_fail
    mov     x6, #0
.Lr_cmp:
    cmp     x6, x24
    b.hs    .Lr_adv
    ldrb    w7, [x25, x6]
    ldrb    w8, [x26, x6]
    cmp     w7, w8
    b.ne    .Lr_fail
    add     x6, x6, #1
    b       .Lr_cmp
.Lr_fail:
    add     x22, x22, #1
.Lr_adv:
    add     x21, x21, #1
    b       .Lr_next
.Lr_done:

.Lreport:
    cbz     x22, .Lpass
    adrp    x1, msg_fail
    add     x1, x1, :lo12:msg_fail
    mov     x2, #29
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
    mov     x2, #27
    bl      hw_print_str
    mov     x0, x28
    bl      hw_print_u64
    adrp    x1, msg_nl
    add     x1, x1, :lo12:msg_nl
    mov     x2, #1
    bl      hw_print_str
    mov     x0, #0
    bl      hw_exit

    .section .rodata
msg_pass:  .ascii "b64: PASS, случаев: "
msg_fail:  .ascii "b64: FAIL, провалов: "
msg_nl:    .ascii "\n"

    .section .bss
    .balign 8
b64_decbuf:
    .space 512
b64_encbuf:
    .space 512

    .section .note.GNU-stack,"",%progbits

    .include "build/vectors_b64.inc"
