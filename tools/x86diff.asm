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

section .bss
buf_a:   resb A_LEN
buf_b:   resb B_LEN
buf_out: resb OUT_LEN
buf_tmp: resb 128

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

section .note.GNU-stack noalloc noexec nowrite progbits
