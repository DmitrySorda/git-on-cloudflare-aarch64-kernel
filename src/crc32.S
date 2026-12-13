// CRC-32 (ISO 3309 / ITU-T V.42), полином 0xEDB88320 — порт на AArch64.
//
// Контракт совпадает с x86-64 ядром (аргументы в x0..x3):
//   crc32_update: x0 = crc (младшие 32), x1 = указатель, x2 = start включ.,
//                 x3 = end исключ.; результат x0 = накопленный crc.
//   crc32_finish: x0 = crc; результат x0 = crc xor 0xFFFFFFFF.
// Используются x0..x5; стек не используется, callee-saved не трогаются.
//
// Таблица 256 слов строится ассемблером (.set/.rept) — те же значения,
// что crc32_table в x86-64 ядре (проверяется стендом против zlib).

    .section .rodata
    .align 4
    .global crc32_table
crc32_table:
    .set .Li, 0
    .rept 256
        .set .Lc, .Li
        .rept 8
            .if (.Lc & 1)
                .set .Lc, (0xEDB88320 ^ (.Lc >> 1))
            .else
                .set .Lc, (.Lc >> 1)
            .endif
        .endr
        .word .Lc
        .set .Li, .Li + 1
    .endr

    .text
    .align 4
    .global crc32_update
crc32_update:
    cmp     x2, x3
    b.hs    .Ldone
    adrp    x4, crc32_table
    add     x4, x4, :lo12:crc32_table
.Lloop:
    ldrb    w5, [x1, x2]
    eor     w5, w5, w0
    and     w5, w5, #0xFF
    lsr     w0, w0, #8
    ldr     w5, [x4, x5, lsl #2]
    eor     w0, w0, w5
    add     x2, x2, #1
    cmp     x2, x3
    b.lo    .Lloop
.Ldone:
    ret
    .global crc32_update_end
crc32_update_end:

    .global crc32_finish
crc32_finish:
    mvn     w0, w0
    ret
    .global crc32_finish_end
crc32_finish_end:

    .section .note.GNU-stack,"",%progbits
