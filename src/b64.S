// Base64 (RFC 4648) — порт на AArch64.
//
// Контракт совпадает с x86-64 ядром (docs/CONTRACT.md основной репы):
//   b64_decode: x0 = вход base64, x1 = длина входа, x2 = буфер вывода;
//               результат x0 = число записанных байт, -1 при недопустимом
//               символе или длине не кратной 4. '=' допустим только в конце
//               и только в последней четвёрке (два '=' — в конце пары).
//   Таблица перекодировки b64_tab — те же 256 значений, что в x86-64 ядре:
//   0..63 — значение sextet, 64 — '=', 0xFF — недопустимый символ.
//
// b64_encode добавлен при порте: в x86-64 ядре кодировщика не было (драйвер
// обходился декодером для Authorization: Basic). Семантика — канонический
// RFC 4648 с паддингом '='; контракт: x0 = вход (байты), x1 = длина,
// x2 = буфер вывода (не меньше 4*((len+2)/3) байт); результат x0 = число
// записанных символов. Ошибок не возвращает: буфер за размером — забота
// вызывающего, как и в остальном ядре.
//
// Регистры: x0-x13 (все вызываемые). Стек не используется, callee-saved
// (x19-x28, fp, lr) не трогаются. x86-64 версия b64_decode сохраняла rbx;
// здесь свободных вызываемых регистров хватает, поэтому push/pop нет.

    .section .rodata
    .align 4
    .global b64_tab
b64_tab:
    .set .Li, 0
    .rept 256
        .if (.Li >= 'A') && (.Li <= 'Z')
            .byte (.Li - 'A')
        .elseif (.Li >= 'a') && (.Li <= 'z')
            .byte (.Li - 'a' + 26)
        .elseif (.Li >= '0') && (.Li <= '9')
            .byte (.Li - '0' + 52)
        .elseif .Li == '+'
            .byte 62
        .elseif .Li == '/'
            .byte 63
        .elseif .Li == '='
            .byte 64
        .else
            .byte 0xFF
        .endif
        .set .Li, .Li + 1
    .endr

    .align 4
    .global b64_enc_tab
b64_enc_tab:
    .set .Lk, 0
    .rept 64
        .if .Lk < 26
            .byte ('A' + .Lk)
        .elseif .Lk < 52
            .byte ('a' + (.Lk - 26))
        .elseif .Lk < 62
            .byte ('0' + (.Lk - 52))
        .elseif .Lk == 62
            .byte '+'
        .else
            .byte '/'
        .endif
        .set .Lk, .Lk + 1
    .endr

    .text
    .align 4
    .global b64_decode
b64_decode:
    cbz     x1, .Lbd_ok_empty          // пустой вход — ноль байт
    tst     x1, #3
    b.ne    .Lbd_bad                   // длина не кратна 4
    mov     x3, #0                     // сколько байт записано
    mov     x4, #0                     // позиция во входе
    adrp    x5, b64_tab
    add     x5, x5, :lo12:b64_tab
.Lbd_group:
    cmp     x4, x1
    b.hs    .Lbd_done
    ldrb    w6, [x0, x4]               // sextet 1
    ldrb    w6, [x5, x6]
    cmp     w6, #63
    b.hi    .Lbd_bad                   // '=' или чужой символ на месте байта 1
    add     x7, x4, #1
    ldrb    w8, [x0, x7]               // sextet 2
    ldrb    w8, [x5, x8]
    cmp     w8, #63
    b.hi    .Lbd_bad
    lsl     w9, w6, #2
    lsr     w11, w8, #4
    orr     w9, w9, w11
    strb    w9, [x2, x3]               // первый байт четвёрки
    add     x3, x3, #1
    add     x7, x4, #2
    ldrb    w10, [x0, x7]              // sextet 3
    ldrb    w10, [x5, x10]
    cmp     w10, #63
    b.hi    .Lbd_pad2                  // конец строки с двумя '='
    and     w9, w8, #0x0F
    lsl     w9, w9, #4
    lsr     w11, w10, #2
    orr     w9, w9, w11
    strb    w9, [x2, x3]               // второй байт четвёрки
    add     x3, x3, #1
    add     x7, x4, #3
    ldrb    w12, [x0, x7]              // sextet 4
    ldrb    w12, [x5, x12]
    cmp     w12, #63
    b.hi    .Lbd_pad1                  // конец строки с одним '='
    and     w9, w10, #3
    lsl     w9, w9, #6
    orr     w9, w9, w12
    strb    w9, [x2, x3]               // третий байт четвёрки
    add     x3, x3, #1
    add     x4, x4, #4
    b       .Lbd_group
.Lbd_pad2:
    cmp     w10, #64                   // здесь обязан быть '='
    b.ne    .Lbd_bad
    add     x7, x4, #4
    cmp     x7, x1
    b.ne    .Lbd_bad                   // '=' не в последней четвёрке
    add     x7, x4, #3
    ldrb    w12, [x0, x7]
    ldrb    w12, [x5, x12]
    cmp     w12, #64
    b.ne    .Lbd_bad                   // второй '=' обязателен
    b       .Lbd_done
.Lbd_pad1:
    cmp     w12, #64                   // здесь обязан быть '='
    b.ne    .Lbd_bad
    add     x7, x4, #4
    cmp     x7, x1
    b.ne    .Lbd_bad                   // '=' не в последней четвёрке
.Lbd_done:
    mov     x0, x3
    ret
.Lbd_ok_empty:
    mov     x0, #0
    ret
.Lbd_bad:
    mov     x0, #-1
    ret
    .global b64_decode_end
b64_decode_end:

    .global b64_encode
b64_encode:
    mov     x3, #0                     // сколько символов записано
    mov     x4, #0                     // позиция во входе
    adrp    x5, b64_enc_tab
    add     x5, x5, :lo12:b64_enc_tab
.Lbe_group:
    add     x9, x4, #3
    cmp     x9, x1
    b.hi    .Lbe_tail                  // остаток меньше трёх байт
    add     x9, x0, x4                 // вход + позиция
    ldrb    w6, [x9]
    ldrb    w8, [x9, #1]
    ldrb    w10, [x9, #2]
    lsl     w6, w6, #16                // 24-битное значение тройки, big-endian:
    lsl     w8, w8, #8                 // V = b0<<16 | b1<<8 | b2
    orr     w6, w6, w8
    orr     w6, w6, w10
    add     x12, x2, x3                // выход + позиция
    lsr     w11, w6, #18
    ldrb    w13, [x5, x11]
    strb    w13, [x12]
    lsr     w11, w6, #12
    and     w11, w11, #63
    ldrb    w13, [x5, x11]
    strb    w13, [x12, #1]
    lsr     w11, w6, #6
    and     w11, w11, #63
    ldrb    w13, [x5, x11]
    strb    w13, [x12, #2]
    and     w11, w6, #63
    ldrb    w13, [x5, x11]
    strb    w13, [x12, #3]
    add     x3, x3, #4
    add     x4, x4, #3
    b       .Lbe_group
.Lbe_tail:
    sub     x7, x1, x4                 // остаток: 0, 1 или 2 байта
    cbz     x7, .Lbe_done
    add     x9, x0, x4
    add     x12, x2, x3
    ldrb    w6, [x9]                   // первый байт остатка
    lsr     w11, w6, #2
    ldrb    w13, [x5, x11]
    strb    w13, [x12]
    and     w11, w6, #3
    lsl     w11, w11, #4
    cmp     x7, #2
    b.ne    .Lbe_pad2
    ldrb    w8, [x9, #1]               // второй байт остатка
    lsr     w10, w8, #4
    orr     w11, w11, w10
    ldrb    w13, [x5, x11]
    strb    w13, [x12, #1]
    and     w11, w8, #0x0F
    lsl     w11, w11, #2
    ldrb    w13, [x5, x11]
    strb    w13, [x12, #2]
    mov     w13, #0x3D                 // '='
    strb    w13, [x12, #3]
    add     x3, x3, #4
    b       .Lbe_done
.Lbe_pad2:
    ldrb    w13, [x5, x11]
    strb    w13, [x12, #1]
    mov     w13, #0x3D                 // '='
    strb    w13, [x12, #2]
    strb    w13, [x12, #3]
    add     x3, x3, #4
.Lbe_done:
    mov     x0, x3
    ret
    .global b64_encode_end
b64_encode_end:

    .section .note.GNU-stack,"",%progbits
