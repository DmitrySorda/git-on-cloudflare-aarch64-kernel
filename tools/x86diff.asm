; Дифференциальный драйвер x86-64: считает набор случаев модулями основного
; проекта (src/*.asm) и пишет результаты в stdout сырым потоком в фиксированном
; порядке. Парный драйвер tools/a64diff.S делает то же самое ядром AArch64 —
; выводы сравниваются байт в байт (make diff-x86). Без libc: write/exit.

default rel

extern adler32_update
extern sha1
extern sha256
extern b64_decode
extern crc32_update
extern crc32_finish

global _start

; Порядок случаев (одинаковый в обоих драйверах):
;   adler32: пусто, len1, 5551, 5552, 5553, 11104, цепочка 5552..11104, 'a'*1000
;   crc32:   внутреннее состояние на 11104 и финальное, пустой диапазон
;   sha1:    "", "abc", 'a'*55, 'a'*56, FIPS-56, 'a'*1000
;   sha256:  то же
;   b64:     QQ==, QUI=, QUJD, QQ@=, QUJ, QQ==QUJD

%define A_LEN 11104
%define B_LEN 1000
%define OUT_LEN 512
%define OUT_STREAM_LEN 4194304   ; весь поток результатов дифференциала

section .bss
buf_a:      resb A_LEN
buf_b:      resb B_LEN
buf_out:    resb OUT_STREAM_LEN
buf_tmp:    resb 8192
apply_buf:  resb 70000
big_base:   resb 262145
big_tgt:    resb 4096
lens_buf:   resb 512
codes_buf:  resb 2048
blcount_buf: resb 256
defl_buf:   resb 200000          ; вывод дефлейта (2*len+запас для 65536)
inf_buf:    resb 200000          ; вывод инфлейта (вход до 65536 + запас)

section .rodata
str_abc:  db "abc"
fips:     db "abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"
b64_1:    db "QQ=="
b64_2:    db "QUI="
b64_3:    db "QUJD"
b64_4:    db "QQ@="
b64_5:    db "QUJ"
b64_6:    db "QQ==QUJD"

section .text
_start:
    ; buf_a: byte[i] = (i*37+11) & 0xFF — одинаковый генератор в обоих драйверах
    lea     rdi, [buf_a]
    xor     ecx, ecx
.fill_a:
    mov     eax, ecx
    imul    eax, eax, 37
    add     eax, 11
    mov     [rdi + rcx], al
    inc     ecx
    cmp     ecx, A_LEN
    jb      .fill_a
    ; buf_b: 'a' * B_LEN
    lea     rdi, [buf_b]
    mov     ecx, B_LEN
    mov     al, 'a'
    rep     stosb

    lea     r12, [buf_out]         ; курсор вывода (callee-saved: adler32
                               ; в x86-64 ядре занимает R8-R11)

    ; --- adler32 ---
    mov     rdi, 1                 ; пустой диапазон
    lea     rsi, [buf_a]
    xor     edx, edx
    xor     ecx, ecx
    call    adler32_update
    mov     [r12], eax
    add     r12, 4
    mov     rdi, 1                 ; len1
    lea     rsi, [buf_a]
    xor     edx, edx
    mov     ecx, 1
    call    adler32_update
    mov     [r12], eax
    add     r12, 4
    mov     rdi, 1                 ; 5551
    lea     rsi, [buf_a]
    xor     edx, edx
    mov     ecx, 5551
    call    adler32_update
    mov     [r12], eax
    add     r12, 4
    mov     rdi, 1                 ; 5552 (граница NMAX)
    lea     rsi, [buf_a]
    xor     edx, edx
    mov     ecx, 5552
    call    adler32_update
    mov     [r12], eax
    add     r12, 4
    mov     rdi, 1                 ; 5553
    lea     rsi, [buf_a]
    xor     edx, edx
    mov     ecx, 5553
    call    adler32_update
    mov     [r12], eax
    add     r12, 4
    mov     rdi, 1                 ; 11104 (два блока)
    lea     rsi, [buf_a]
    xor     edx, edx
    mov     ecx, A_LEN
    call    adler32_update
    mov     [r12], eax
    add     r12, 4
    mov     edi, eax               ; цепочка: продолжение с 5552
    lea     rsi, [buf_a]
    mov     edx, 5552
    mov     ecx, A_LEN
    call    adler32_update
    mov     [r12], eax
    add     r12, 4
    mov     rdi, 1                 ; 'a' * 1000
    lea     rsi, [buf_b]
    xor     edx, edx
    mov     ecx, B_LEN
    call    adler32_update
    mov     [r12], eax
    add     r12, 4

    ; --- crc32 ---
    mov     rdi, -1                ; внутреннее состояние, 11104 байта
    lea     rsi, [buf_a]
    xor     edx, edx
    mov     ecx, A_LEN
    call    crc32_update
    mov     [r12], eax
    add     r12, 4
    mov     edi, eax
    call    crc32_finish
    mov     [r12], eax
    add     r12, 4
    mov     rdi, -1                ; пустой диапазон
    lea     rsi, [buf_a]
    xor     edx, edx
    xor     ecx, ecx
    call    crc32_update
    mov     [r12], eax
    add     r12, 4

    ; --- sha1 ---
    lea     rdi, [buf_a]           ; пустая строка: указатель не читается
    xor     esi, esi
    mov     rdx, r12
    call    sha1
    add     r12, 20
    lea     rdi, [str_abc]
    mov     esi, 3
    mov     rdx, r12
    call    sha1
    add     r12, 20
    lea     rdi, [buf_b]           ; 'a' * 55
    mov     esi, 55
    mov     rdx, r12
    call    sha1
    add     r12, 20
    lea     rdi, [buf_b]           ; 'a' * 56 (граница паддинга)
    mov     esi, 56
    mov     rdx, r12
    call    sha1
    add     r12, 20
    lea     rdi, [fips]
    mov     esi, 56
    mov     rdx, r12
    call    sha1
    add     r12, 20
    lea     rdi, [buf_b]
    mov     esi, B_LEN
    mov     rdx, r12
    call    sha1
    add     r12, 20

    ; --- sha256 ---
    lea     rdi, [buf_a]
    xor     esi, esi
    mov     rdx, r12
    call    sha256
    add     r12, 32
    lea     rdi, [str_abc]
    mov     esi, 3
    mov     rdx, r12
    call    sha256
    add     r12, 32
    lea     rdi, [buf_b]
    mov     esi, 55
    mov     rdx, r12
    call    sha256
    add     r12, 32
    lea     rdi, [buf_b]
    mov     esi, 56
    mov     rdx, r12
    call    sha256
    add     r12, 32
    lea     rdi, [buf_b]
    mov     esi, B_LEN
    mov     rdx, r12
    call    sha256
    add     r12, 32

    ; --- b64_decode (rax = число байт или -1) ---
    lea     rdi, [b64_1]
    mov     esi, 4
    lea     rdx, [buf_tmp]
    call    b64_decode
    mov     [r12], rax
    add     r12, 8
    lea     rdi, [b64_2]
    mov     esi, 4
    lea     rdx, [buf_tmp]
    call    b64_decode
    mov     [r12], rax
    add     r12, 8
    lea     rdi, [b64_3]
    mov     esi, 4
    lea     rdx, [buf_tmp]
    call    b64_decode
    mov     [r12], rax
    add     r12, 8
    lea     rdi, [b64_4]
    mov     esi, 4
    lea     rdx, [buf_tmp]
    call    b64_decode
    mov     [r12], rax
    add     r12, 8
    lea     rdi, [b64_5]
    mov     esi, 3
    lea     rdx, [buf_tmp]
    call    b64_decode
    mov     [r12], rax
    add     r12, 8
    lea     rdi, [b64_6]           ; '=' не в последней четвёрке
    mov     esi, 8
    lea     rdx, [buf_tmp]
    call    b64_decode
    mov     [r12], rax
    add     r12, 8

    ; ===== дельта и OFS-расстояние (раскладка та же, что в tools/a64diff.S) =====
    extern ofs_delta_distance
    extern delta_varint
    extern delta_insert_instr
    extern delta_copy_instr
    extern delta_emit_copies
    extern delta_flush_literals
    extern delta_match_len
    extern delta_hash4
    extern delta_create
    extern delta_apply
    extern delta_varint_at
    extern huff_lengths
    extern huff_codes

    ; --- OFS-расстояние ---
    lea     rbx, [ofs_tab]
    mov     r13, [ofs_count]
    xor     rbp, rbp
.d_ofs:
    cmp     rbp, r13
    jae     .d_ofs_done
    imul    r14, rbp, 24
    add     r14, rbx
    mov     qword [buf_tmp], 0
    mov     rdi, [r14]
    lea     rsi, [buf_tmp]
    call    ofs_delta_distance
    mov     [r12], rax
    add     r12, 8
    mov     rax, [buf_tmp]
    mov     [r12], rax
    add     r12, 8
    inc     rbp
    jmp     .d_ofs
.d_ofs_done:

    ; --- delta_varint ---
    lea     rbx, [varint_tab]
    mov     r13, [varint_count]
    xor     rbp, rbp
.d_varint:
    cmp     rbp, r13
    jae     .d_varint_done
    imul    r14, rbp, 24
    add     r14, rbx
    mov     qword [buf_tmp], 0
    mov     rdi, [r14]
    lea     rsi, [buf_tmp]
    call    delta_varint
    mov     [r12], rax
    add     r12, 8
    mov     rax, [buf_tmp]
    mov     [r12], rax
    add     r12, 8
    inc     rbp
    jmp     .d_varint
.d_varint_done:

    ; --- delta_insert_instr ---
    lea     rbx, [insert_tab]
    mov     r13, [insert_count]
    xor     rbp, rbp
.d_insert:
    cmp     rbp, r13
    jae     .d_insert_done
    imul    r14, rbp, 32
    add     r14, rbx
    mov     edi, [r14 + 8]
    mov     rsi, [r14 + 0]
    lea     rdx, [buf_tmp]
    call    delta_insert_instr
    mov     [r12], rax
    add     r12, 8
    lea     rsi, [buf_tmp]
    mov     rcx, rax
    call    .copy_out
    inc     rbp
    jmp     .d_insert
.d_insert_done:

    ; --- delta_copy_instr ---
    lea     rbx, [copy_tab]
    mov     r13, [copy_count]
    xor     rbp, rbp
.d_copy:
    cmp     rbp, r13
    jae     .d_copy_done
    imul    r14, rbp, 32
    add     r14, rbx
    mov     edi, [r14 + 0]
    mov     esi, [r14 + 8]
    lea     rdx, [buf_tmp]
    call    delta_copy_instr
    mov     [r12], rax
    add     r12, 8
    lea     rsi, [buf_tmp]
    mov     rcx, rax
    call    .copy_out
    inc     rbp
    jmp     .d_copy
.d_copy_done:

    ; --- delta_emit_copies ---
    lea     rbx, [emit_tab]
    mov     r13, [emit_count]
    xor     rbp, rbp
.d_emit:
    cmp     rbp, r13
    jae     .d_emit_done
    imul    r14, rbp, 32
    add     r14, rbx
    mov     edi, [r14 + 0]
    mov     esi, [r14 + 8]
    lea     rdx, [buf_tmp]
    call    delta_emit_copies
    mov     [r12], rax
    add     r12, 8
    lea     rsi, [buf_tmp]
    mov     rcx, rax
    call    .copy_out
    inc     rbp
    jmp     .d_emit
.d_emit_done:

    ; --- delta_flush_literals ---
    lea     rbx, [flush_tab]
    mov     r13, [flush_count]
    xor     rbp, rbp
.d_flush:
    cmp     rbp, r13
    jae     .d_flush_done
    imul    r14, rbp, 32
    add     r14, rbx
    mov     rdi, [r14 + 0]
    mov     esi, [r14 + 8]
    lea     rdx, [buf_tmp]
    call    delta_flush_literals
    mov     [r12], rax
    add     r12, 8
    lea     rsi, [buf_tmp]
    mov     rcx, rax
    call    .copy_out
    inc     rbp
    jmp     .d_flush
.d_flush_done:

    ; --- delta_match_len ---
    lea     rbx, [match_tab]
    mov     r13, [match_count]
    xor     rbp, rbp
.d_match:
    cmp     rbp, r13
    jae     .d_match_done
    imul    r14, rbp, 32
    add     r14, rbx
    mov     rdi, [r14 + 0]
    mov     rsi, [r14 + 8]
    mov     edx, [r14 + 16]
    call    delta_match_len
    mov     eax, eax
    mov     [r12], rax
    add     r12, 8
    inc     rbp
    jmp     .d_match
.d_match_done:

    ; --- delta_hash4 ---
    lea     rbx, [hash_tab]
    mov     r13, [hash_count]
    xor     rbp, rbp
.d_hash:
    cmp     rbp, r13
    jae     .d_hash_done
    imul    r14, rbp, 16
    add     r14, rbx
    mov     edi, [r14 + 0]
    call    delta_hash4
    mov     eax, eax
    mov     [r12], rax
    add     r12, 8
    inc     rbp
    jmp     .d_hash
.d_hash_done:

    ; --- delta_create ---
    lea     rbx, [create_tab]
    mov     r13, [create_count]
    xor     rbp, rbp
.d_create:
    cmp     rbp, r13
    jae     .d_create_done
    imul    r14, rbp, 56
    add     r14, rbx
    mov     rax, [r14 + 48]
    test    rax, rax
    jz      .d_create_stored
    mov     rdi, [r14 + 8]
    lea     rsi, [big_base]
    call    .fill
    mov     rdi, [r14 + 24]
    lea     rsi, [big_tgt]
    call    .fill
    lea     rdi, [big_base]
    mov     rsi, [r14 + 8]
    lea     rdx, [big_tgt]
    mov     rcx, [r14 + 24]
    jmp     .d_create_call
.d_create_stored:
    mov     rdi, [r14 + 0]
    mov     rsi, [r14 + 8]
    mov     rdx, [r14 + 16]
    mov     rcx, [r14 + 24]
.d_create_call:
    lea     r8, [buf_tmp]
    call    delta_create
    mov     [r12], rax
    add     r12, 8
    lea     rsi, [buf_tmp]
    mov     rcx, rax
    call    .copy_out
    inc     rbp
    jmp     .d_create
.d_create_done:

    ; --- delta_apply ---
    lea     rbx, [apply_tab]
    mov     r13, [apply_count]
    xor     rbp, rbp
.d_apply:
    cmp     rbp, r13
    jae     .d_apply_done
    imul    r14, rbp, 64
    add     r14, rbx
    mov     rdi, [r14 + 0]
    mov     rsi, [r14 + 8]
    mov     rdx, [r14 + 16]
    mov     rcx, [r14 + 24]
    lea     r8, [apply_buf]
    mov     r9, [r14 + 32]
    call    delta_apply
    mov     [r12], rax
    add     r12, 8
    cmp     rax, 0
    jl      .d_apply_next
    lea     rsi, [apply_buf]
    mov     rcx, rax
    call    .copy_out
.d_apply_next:
    inc     rbp
    jmp     .d_apply
.d_apply_done:

    ; --- delta_varint_at ---
    lea     rbx, [at_tab]
    mov     r13, [at_count]
    xor     rbp, rbp
.d_at:
    cmp     rbp, r13
    jae     .d_at_done
    imul    r14, rbp, 48
    add     r14, rbx
    mov     rdi, [r14 + 0]
    mov     rsi, [r14 + 8]
    mov     rdx, [r14 + 16]
    call    delta_varint_at
    mov     [r12], rax
    mov     [r12 + 8], r8
    mov     [r12 + 16], rdx
    add     r12, 24
    inc     rbp
    jmp     .d_at
.d_at_done:

    ; --- Хаффман: длины и канонические коды ---
    lea     rbx, [huff_tab]
    mov     r13, [huff_count]
    xor     rbp, rbp
.d_huff:
    cmp     rbp, r13
    jae     .d_huff_done
    imul    r14, rbp, 80
    add     r14, rbx
    mov     rdi, [r14 + 0]
    mov     esi, [r14 + 8]
    mov     edx, [r14 + 16]
    lea     rcx, [lens_buf]
    call    huff_lengths
    mov     eax, eax
    mov     [r12], rax
    add     r12, 8
    lea     rdi, [lens_buf]
    mov     esi, [r14 + 8]
    lea     rdx, [codes_buf]
    lea     rcx, [blcount_buf]
    call    huff_codes
    lea     rsi, [lens_buf]
    mov     rcx, [r14 + 8]
    call    .copy_out
    call    .emit_hcodes
    inc     rbp
    jmp     .d_huff
.d_huff_done:

    ; ===== deflate: сжатие на одних и тех же входах =====
    extern deflate_fixed
    extern deflate_dyn
    extern deflate_dyn_lim
    lea     rbx, [defl_tab]
    mov     r13, [defl_count]
    xor     rbp, rbp
.d_defl:
    cmp     rbp, r13
    jae     .d_defl_done
    imul    r14, rbp, 96
    add     r14, rbx
    mov     rdi, [r14 + 0]           ; фиксированный блок
    mov     rsi, [r14 + 8]
    lea     rdx, [defl_buf]
    call    deflate_fixed
    mov     [r12], rax
    add     r12, 8
    lea     rsi, [defl_buf]
    mov     rcx, rax
    call    .copy_out
    mov     rdi, [r14 + 0]           ; динамический блок
    mov     rsi, [r14 + 8]
    lea     rdx, [defl_buf]
    call    deflate_dyn
    mov     [r12], rax
    add     r12, 8
    lea     rsi, [defl_buf]
    mov     rcx, rax
    call    .copy_out
    mov     rdi, [r14 + 0]           ; несколько блоков (малый предел)
    mov     rsi, [r14 + 8]
    lea     rdx, [defl_buf]
    mov     ecx, [r14 + 64]
    call    deflate_dyn_lim
    mov     [r12], rax
    add     r12, 8
    lea     rsi, [defl_buf]
    mov     rcx, rax
    call    .copy_out
    mov     rdi, [r14 + 0]           ; тот же предел, но совсем малый
    mov     rsi, [r14 + 8]
    lea     rdx, [defl_buf]
    mov     ecx, [r14 + 88]
    call    deflate_dyn_lim
    mov     [r12], rax
    add     r12, 8
    lea     rsi, [defl_buf]
    mov     rcx, rax
    call    .copy_out
    inc     rbp
    jmp     .d_defl
.d_defl_done:

    ; ===== inflate: разжатие на одних и тех же потоках =====
    ; На каждый случай: inflate (предела нет) и, если в записи задана
    ; вместимость, inflate_lim. Раскладка прогона: 8 байт кода возврата,
    ; 4 байта inf_err, 8 байт числа записанных байт, 8 байт смещения первого
    ; байта за zlib-потоком (только при успехе, иначе 0) и сам вывод.
    extern inflate
    extern inflate_lim
    extern inf_out
    extern inf_err
    lea     rbx, [inf_tab]
    mov     r13, [inf_count]
    xor     rbp, rbp
.d_inf:
    cmp     rbp, r13
    jae     .d_inf_done
    imul    r14, rbp, 96
    add     r14, rbx
    mov     rdi, [r14 + 0]
    mov     rsi, [r14 + 8]
    lea     rdx, [inf_buf]
    call    inflate
    mov     r15, rax
    mov     [r12], rax
    add     r12, 8
    mov     eax, [inf_err]
    mov     [r12], eax
    add     r12, 4
    mov     rax, [inf_out]
    lea     rcx, [inf_buf]
    sub     rax, rcx                 ; сколько байт записано
    mov     [r12], rax
    add     r12, 8
    xor     edx, edx
    test    r15, r15
    js      .d_inf_pe
    mov     rdx, r9
    sub     rdx, [r14 + 0]           ; первый байт за zlib-потоком
.d_inf_pe:
    mov     [r12], rdx
    add     r12, 8
    lea     rsi, [inf_buf]
    mov     rcx, rax
    call    .copy_out
    mov     ecx, [r14 + 48]          ; вместимость для inflate_lim
    test    ecx, ecx
    jz      .d_inf_next
    mov     rdi, [r14 + 0]
    mov     rsi, [r14 + 8]
    lea     rdx, [inf_buf]
    call    inflate_lim
    mov     r15, rax
    mov     [r12], rax
    add     r12, 8
    mov     eax, [inf_err]
    mov     [r12], eax
    add     r12, 4
    mov     rax, [inf_out]
    lea     rcx, [inf_buf]
    sub     rax, rcx
    mov     [r12], rax
    add     r12, 8
    xor     edx, edx
    test    r15, r15
    js      .d_inf_pe2
    mov     rdx, r9
    sub     rdx, [r14 + 0]
.d_inf_pe2:
    mov     [r12], rdx
    add     r12, 8
    lea     rsi, [inf_buf]
    mov     rcx, rax
    call    .copy_out
.d_inf_next:
    inc     rbp
    jmp     .d_inf
.d_inf_done:

    ; записать поток результатов и выйти
    lea     rsi, [buf_out]
    mov     rdx, r12
    lea     rax, [buf_out]
    sub     rdx, rax
    mov     rax, 1
    mov     rdi, 1
    syscall
    mov     rax, 60
    xor     edi, edi
    syscall

; .copy_out: rsi = источник, rcx = длина — копирует в курсор r12.
; .fill: rdi = длина, rsi = буфер -> buf[i] = (i*37+11) & 0xFF.
; .emit_hcodes: r14 = запись таблицы — 4 байта кода на символ с длиной != 0.
.copy_out:
    test    rcx, rcx
    jz      .copy_ret
.copy_loop:
    mov     al, [rsi]
    mov     [r12], al
    inc     rsi
    inc     r12
    dec     rcx
    jnz     .copy_loop
.copy_ret:
    ret
.fill:
    xor     ecx, ecx
.fill_loop:
    cmp     rcx, rdi
    jae     .fill_done
    mov     eax, ecx
    imul    eax, eax, 37
    add     eax, 11
    mov     [rsi + rcx], al
    inc     rcx
    jmp     .fill_loop
.fill_done:
    ret
.emit_hcodes:
    lea     rsi, [lens_buf]
    lea     rdx, [codes_buf]
    mov     rcx, [r14 + 8]
    xor     r9, r9
.ec_loop:
    cmp     r9, rcx
    jae     .ec_done
    movzx   eax, byte [rsi + r9]
    test    eax, eax
    jz      .ec_next
    mov     eax, [rdx + r9 * 4]
    mov     [r12], eax
    add     r12, 4
.ec_next:
    inc     r9
    jmp     .ec_loop
.ec_done:
    ret

section .note.GNU-stack noalloc noexec nowrite progbits

%include "build/vectors_deflate_nasm.inc"
%include "build/vectors_inflate_nasm.inc"
%include "build/vectors_ofsdelta_nasm.inc"
%include "build/vectors_delta_nasm.inc"
%include "build/vectors_huff_nasm.inc"
