// Объектная модель git: заголовок объекта, sha в hex и поля коммита.
// Слой работает только с буферами в памяти: системных вызовов и файлов нет.
//
// Порт x86-64 ядра (src/objmodel.asm основного проекта), символы 1:1.
// Возвраты — по порядку в x0, x1, x2 (как R8/RDX в x86-64 отдавались после RAX):
//   obj_parse_header:   x0 = данные объекта, x1 = длина.
//                       x0 = тип (1 commit, 2 tree, 3 blob, 4 tag; 0 — битый
//                       заголовок), x1 = смещение тела (после "\0").
//                       Битый: тип вне 1..4, размер не десятичный, нет
//                       пробела или "\0", размер с ведущими нулями или знаком.
//   obj_header_encode:  w0 = тип 1..4, w1 = размер, x2 = буфер (>= 32 байт).
//                       x0 = записано байт; 0 — неверный тип.
//   sha_hex_to_bin:     x0 = 40 hex-символов, x1 = буфер на 20 байт.
//                       x0 = 1 при успехе, 0 — не hex. Без стека.
//   sha_bin_to_hex:     x0 = 20 байт, x1 = буфер на 40 байт (строчные).
//                       x0 = 1; без стека.
//   commit_next_sha:    x0 = тело коммита, x1 = длина тела, x2 = курсор
//                       (0 в первый раз). x0 = указатель на 40 hex после
//                       "tree " или "parent " в начале строки, x1 = 1 для
//                       tree и 2 для parent, x2 = курсор для следующего
//                       вызова; x0 = 0 — строк не осталось (тогда x1 = 0).
//                       Заголовки коммита кончаются на первой пустой строке,
//                       поэтому ложные "tree <sha>" и "parent <sha>" из
//                       сообщения не разбираются. Строка, где после ключевого
//                       слова нет ровно 40 hex до конца строки, пропускается.
//   commit_tree_sha:    x0 = тело, x1 = длина, x2 = буфер на 20 байт.
//                       x0 = 1 и 20 байт двоичного SHA первого tree;
//                       0 — tree нет.
//
// Callee-saved (x19-x28, fp, lr) не изменяются; байты за пределами
// [вход, вход + длина) не читаются. Стек — кадром только в commit_tree_sha,
// у которой есть вызовы; остальные функции листовые. Little-endian (AArch64 LE).

    .section .rodata
    .align 4

    .global obj_hdr_commit
    .global obj_hdr_tree
    .global obj_hdr_blob
    .global obj_hdr_tag
    .global hex_digits

obj_hdr_commit:
    .ascii "commit "
obj_hdr_tree:
    .ascii "tree "
obj_hdr_blob:
    .ascii "blob "
obj_hdr_tag:
    .ascii "tag "
hex_digits:
    .ascii "0123456789abcdef"

    .text
    .align 4

// Разбор заголовка "<тип> <размер>\0": x0 = тип, x1 = смещение тела.
    .global obj_parse_header
    .global obj_parse_header_end

obj_parse_header:
    cmp     x1, #6                   // короче "tag 0\0" заголовка не бывает
    b.lo    .Loph_bad
    ldrb    w2, [x0]
    cmp     w2, #0x63                // 'c'
    b.eq    .Loph_commit
    cmp     w2, #0x74                // 't'
    b.eq    .Loph_t
    cmp     w2, #0x62                // 'b'
    b.eq    .Loph_blob
    b       .Loph_bad
.Loph_commit:
    cmp     x1, #7                   // "commit " целиком
    b.lo    .Loph_bad
    ldrb    w2, [x0, #1]
    cmp     w2, #0x6F                // 'o'
    b.ne    .Loph_bad
    ldrb    w2, [x0, #2]
    cmp     w2, #0x6D                // 'm'
    b.ne    .Loph_bad
    ldrb    w2, [x0, #3]
    cmp     w2, #0x6D                // 'm'
    b.ne    .Loph_bad
    ldrb    w2, [x0, #4]
    cmp     w2, #0x69                // 'i'
    b.ne    .Loph_bad
    ldrb    w2, [x0, #5]
    cmp     w2, #0x74                // 't'
    b.ne    .Loph_bad
    ldrb    w2, [x0, #6]
    cmp     w2, #0x20                // ' '
    b.ne    .Loph_bad
    mov     x8, #1                   // тип commit
    mov     x9, #7                   // где начинается размер
    b       .Loph_size
.Loph_t:
    ldrb    w2, [x0, #1]
    cmp     w2, #0x72                // 'r' — tree
    b.eq    .Loph_tree
    cmp     w2, #0x61                // 'a' — tag
    b.ne    .Loph_bad
    ldrb    w2, [x0, #2]
    cmp     w2, #0x67                // 'g'
    b.ne    .Loph_bad
    ldrb    w2, [x0, #3]
    cmp     w2, #0x20                // ' '
    b.ne    .Loph_bad
    mov     x8, #4                   // тип tag
    mov     x9, #4
    b       .Loph_size
.Loph_tree:
    ldrb    w2, [x0, #2]
    cmp     w2, #0x65                // 'e'
    b.ne    .Loph_bad
    ldrb    w2, [x0, #3]
    cmp     w2, #0x65                // 'e'
    b.ne    .Loph_bad
    ldrb    w2, [x0, #4]
    cmp     w2, #0x20                // ' '
    b.ne    .Loph_bad
    mov     x8, #2                   // тип tree
    mov     x9, #5
    b       .Loph_size
.Loph_blob:
    ldrb    w2, [x0, #1]
    cmp     w2, #0x6C                // 'l'
    b.ne    .Loph_bad
    ldrb    w2, [x0, #2]
    cmp     w2, #0x6F                // 'o'
    b.ne    .Loph_bad
    ldrb    w2, [x0, #3]
    cmp     w2, #0x62                // 'b'
    b.ne    .Loph_bad
    ldrb    w2, [x0, #4]
    cmp     w2, #0x20                // ' '
    b.ne    .Loph_bad
    mov     x8, #3                   // тип blob
    mov     x9, #5
.Loph_size:
    cmp     x9, x1
    b.hs    .Loph_bad
    ldrb    w2, [x0, x9]
    cmp     w2, #0x30                // '0'
    b.lo    .Loph_bad                // сюда же '+' и '-'
    cmp     w2, #0x39                // '9'
    b.hi    .Loph_bad
    cmp     w2, #0x30
    b.ne    .Loph_digits_first
    add     x9, x9, #1               // ноль может быть только один
    cmp     x9, x1
    b.hs    .Loph_bad
    ldrb    w2, [x0, x9]
    cbnz    w2, .Loph_bad            // ведущий ноль или не десятичный размер
    b       .Loph_ok
.Loph_digits_first:
    add     x9, x9, #1
.Loph_digits:
    cmp     x9, x1
    b.hs    .Loph_bad                // до "\0" не дошли
    ldrb    w2, [x0, x9]
    cmp     w2, #0x30
    b.lo    .Loph_after_digits
    cmp     w2, #0x39
    b.hi    .Loph_after_digits
    add     x9, x9, #1
    b       .Loph_digits
.Loph_after_digits:
    cbnz    w2, .Loph_bad            // в размере не цифра и не конец
.Loph_ok:
    add     x1, x9, #1
    mov     x0, x8
    ret
.Loph_bad:
    mov     x0, #0
    mov     x1, #0
    ret
obj_parse_header_end:

// Сборка заголовка объекта: x0 = число байт, 0 — неверный тип.
    .align 4
    .global obj_header_encode
    .global obj_header_encode_end

obj_header_encode:
    mov     w9, w1                   // размер
    cmp     w0, #1
    b.eq    .Lohe_commit
    cmp     w0, #2
    b.eq    .Lohe_tree
    cmp     w0, #3
    b.eq    .Lohe_blob
    cmp     w0, #4
    b.eq    .Lohe_tag
    mov     x0, #0
    ret
.Lohe_commit:
    adrp    x3, obj_hdr_commit
    add     x3, x3, :lo12:obj_hdr_commit
    mov     x4, #7
    b       .Lohe_copy
.Lohe_tree:
    adrp    x3, obj_hdr_tree
    add     x3, x3, :lo12:obj_hdr_tree
    mov     x4, #5
    b       .Lohe_copy
.Lohe_blob:
    adrp    x3, obj_hdr_blob
    add     x3, x3, :lo12:obj_hdr_blob
    mov     x4, #5
    b       .Lohe_copy
.Lohe_tag:
    adrp    x3, obj_hdr_tag
    add     x3, x3, :lo12:obj_hdr_tag
    mov     x4, #4
.Lohe_copy:
    mov     x8, x2                   // начало вывода
    mov     x5, x2                   // курсор вывода
    mov     x6, #0
.Lohe_cploop:
    cmp     x6, x4
    b.hs    .Lohe_cpdone
    ldrb    w7, [x3, x6]
    strb    w7, [x5, x6]
    add     x6, x6, #1
    b       .Lohe_cploop
.Lohe_cpdone:
    add     x5, x5, x4               // курсор за префиксом типа
    mov     x10, #1                  // старший разряд размера
.Lohe_pow:
    mov     x0, x10
    mov     w11, #10
    mul     x0, x0, x11
    cmp     x0, x9
    b.hi    .Lohe_digits
    mov     x10, x0
    b       .Lohe_pow
.Lohe_digits:
    mov     x0, x9
    udiv    x0, x0, x10              // разряд
    msub    x1, x0, x10, x9          // остаток
    add     w7, w0, #0x30
    strb    w7, [x5]
    add     x5, x5, #1
    mov     x9, x1
    mov     x0, x10
    mov     w11, #10
    udiv    x10, x0, x11
    cbnz    x10, .Lohe_digits
    strb    wzr, [x5]
    add     x5, x5, #1
    sub     x0, x5, x8
    ret
obj_header_encode_end:

// 40 hex-символов в 20 байт: x0 = 1 успех, 0 — не hex. Без стека.
    .align 4
    .global sha_hex_to_bin
    .global sha_hex_to_bin_end

sha_hex_to_bin:
    mov     x3, #0                   // позиция во входе
    mov     x4, #0                   // позиция в выводе
.Lhxb_loop:
    cmp     x3, #40
    b.hs    .Lhxb_ok
    ldrb    w2, [x0, x3]
    cmp     w2, #0x30                // '0'
    b.lo    .Lhxb_bad
    cmp     w2, #0x39                // '9'
    b.ls    .Lhxb_dec
    cmp     w2, #0x41                // 'A'
    b.lo    .Lhxb_bad
    cmp     w2, #0x46                // 'F'
    b.ls    .Lhxb_upper
    cmp     w2, #0x61                // 'a'
    b.lo    .Lhxb_bad
    cmp     w2, #0x66                // 'f'
    b.hi    .Lhxb_bad
    sub     w2, w2, #87              // 'a' - 10
    b       .Lhxb_have
.Lhxb_upper:
    sub     w2, w2, #55              // 'A' - 10
    b       .Lhxb_have
.Lhxb_dec:
    sub     w2, w2, #0x30
.Lhxb_have:
    tst     x3, #1
    b.ne    .Lhxb_low
    lsl     w2, w2, #4
    strb    w2, [x1, x4]
    b       .Lhxb_next
.Lhxb_low:
    ldrb    w5, [x1, x4]
    orr     w2, w2, w5
    strb    w2, [x1, x4]
    add     x4, x4, #1
.Lhxb_next:
    add     x3, x3, #1
    b       .Lhxb_loop
.Lhxb_ok:
    mov     x0, #1
    ret
.Lhxb_bad:
    mov     x0, #0
    ret
sha_hex_to_bin_end:

// 20 байт в 40 строчных hex-символов. Без стека.
    .align 4
    .global sha_bin_to_hex
    .global sha_bin_to_hex_end

sha_bin_to_hex:
    adrp    x3, hex_digits
    add     x3, x3, :lo12:hex_digits
    mov     x2, #0
.Lb2h_loop:
    cmp     x2, #20
    b.hs    .Lb2h_done
    ldrb    w4, [x0, x2]
    ubfx    x5, x4, #4, #4           // старший nibble
    and     x6, x4, #15             // младший nibble
    add     x8, x2, x2
    ldrb    w7, [x3, x5]
    strb    w7, [x1, x8]
    add     x8, x8, #1
    ldrb    w7, [x3, x6]
    strb    w7, [x1, x8]
    add     x2, x2, #1
    b       .Lb2h_loop
.Lb2h_done:
    mov     x0, #1
    ret
sha_bin_to_hex_end:

// Следующее поле tree/parent заголовка коммита: x0, x1, x2 по контракту.
// Первая пустая строка закрывает блок заголовков (дальше идёт сообщение).
    .align 4
    .global commit_next_sha
    .global commit_next_sha_end

commit_next_sha:
    mov     x9, x0                   // тело
    mov     x10, x1                  // длина
    mov     x11, x2                  // начало строки
.Lcns_line:
    cmp     x11, x10
    b.hs    .Lcns_none
    mov     x12, x11
.Lcns_eol:
    cmp     x12, x10
    b.hs    .Lcns_eol_end
    ldrb    w14, [x9, x12]
    cmp     w14, #10
    b.eq    .Lcns_eol_end
    add     x12, x12, #1
    b       .Lcns_eol
.Lcns_eol_end:
    mov     x13, x12                 // конец строки без '\n'
    sub     x14, x13, x11            // длина строки
    cbz     x14, .Lcns_none          // пустая строка — заголовки кончились
    cmp     x14, #45                 // "tree " + 40 hex
    b.eq    .Lcns_tree
    cmp     x14, #47                 // "parent " + 40 hex
    b.eq    .Lcns_parent
    b       .Lcns_skip
.Lcns_tree:
    ldr     w14, [x9, x11]
    mov     w15, #0x7274             // "tree": "tr" младшим словом,
    movk    w15, #0x6565, lsl #16    //      "ee" старшим
    cmp     w14, w15
    b.ne    .Lcns_skip
    add     x14, x11, #4
    ldrb    w15, [x9, x14]
    cmp     w15, #0x20               // ' '
    b.ne    .Lcns_skip
    add     x15, x9, x11
    add     x15, x15, #5
    mov     x8, #1
    b       .Lcns_hex
.Lcns_parent:
    ldr     w14, [x9, x11]
    mov     w15, #0x6170             // "pare": "pa" младшим словом,
    movk    w15, #0x6572, lsl #16    //        "re" старшим
    cmp     w14, w15
    b.ne    .Lcns_skip
    add     x14, x11, #4
    ldrh    w15, [x9, x14]
    mov     w16, #0x746E            // "nt"
    cmp     w15, w16
    b.ne    .Lcns_skip
    add     x14, x11, #6
    ldrb    w15, [x9, x14]
    cmp     w15, #0x20               // ' '
    b.ne    .Lcns_skip
    add     x15, x9, x11
    add     x15, x15, #7
    mov     x8, #2
.Lcns_hex:
    mov     x14, #0
.Lcns_hex_loop:
    cmp     x14, #40
    b.hs    .Lcns_found
    ldrb    w16, [x15, x14]
    cmp     w16, #0x30               // '0'
    b.lo    .Lcns_skip
    cmp     w16, #0x39               // '9'
    b.ls    .Lcns_hex_next
    cmp     w16, #0x61               // 'a'
    b.lo    .Lcns_hex_upper
    cmp     w16, #0x66               // 'f'
    b.ls    .Lcns_hex_next
    b       .Lcns_skip
.Lcns_hex_upper:
    cmp     w16, #0x41               // 'A'
    b.lo    .Lcns_skip
    cmp     w16, #0x46               // 'F'
    b.hi    .Lcns_skip
.Lcns_hex_next:
    add     x14, x14, #1
    b       .Lcns_hex_loop
.Lcns_found:
    mov     x0, x15
    mov     x1, x8
    mov     x2, x13
    cmp     x2, x10
    b.hs    .Lcns_found_ret
    add     x2, x2, #1               // курсор — начало следующей строки
.Lcns_found_ret:
    ret
.Lcns_skip:
    mov     x11, x13
    cmp     x11, x10
    b.hs    .Lcns_none
    add     x11, x11, #1             // через '\n'
    b       .Lcns_line
.Lcns_none:
    mov     x0, #0
    mov     x1, #0
    mov     x2, x10
    ret
commit_next_sha_end:

// Двоичный SHA первого tree коммита: x0 = 1, иначе 0.
    .align 4
    .global commit_tree_sha
    .global commit_tree_sha_end

commit_tree_sha:
    stp     x29, x30, [sp, #-48]!
    stp     x19, x20, [sp, #16]
    str     x21, [sp, #32]
    mov     x19, x0                  // тело
    mov     x20, x1                  // длина
    mov     x21, x2                  // буфер на 20 байт
    mov     x2, #0
.Lcts_loop:
    mov     x0, x19
    mov     x1, x20
    bl      commit_next_sha
    cbz     x0, .Lcts_none
    cmp     x1, #1
    b.eq    .Lcts_found
    b       .Lcts_loop
.Lcts_found:
    mov     x1, x21
    bl      sha_hex_to_bin
    b       .Lcts_ret
.Lcts_none:
    mov     x0, #0
.Lcts_ret:
    ldr     x21, [sp, #32]
    ldp     x19, x20, [sp, #16]
    ldp     x29, x30, [sp], #48
    ret
commit_tree_sha_end:

    .section .note.GNU-stack,"",%progbits
