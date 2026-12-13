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

extern pack_read_header
extern pack_next_header
extern pack_read_ofs
extern pack_read_ref_delta
extern pack_inflate_entry

extern tree_next_entry
extern tree_find_entry
extern tag_field
extern tag_target
extern odb_idx_find
extern odb_gitidx_find
extern odb_gitidx_prefix_range
extern odb_shortest_unique
extern odb_find_prefix
extern odb_prefix_candidates
extern odb_shortest_prefix

extern odb_open
extern odb_get
extern object_sha
extern odb_put

extern commit_next_parent
extern commit_committer_time
extern ident_time
extern ident_calendar
extern hist_seen
extern hist_pq_push
extern hist_pq_pop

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
buf_req:    resb 72                ; запросы refs_find_packed / idxhash
buf_res:    resb 24                ; результат refs_find_packed
buf_table:  resb 2048              ; таблица гнёзд (до 2^8 записей по 8 байт)
buf_dup:    resb 1024              ; буфер тела для odb_get_hashed
cns_a:      resq 1
cns_b:      resq 1
cns_c:      resq 1
cns_d:      resq 1
od_gbuf:    resb 65536
od_scratch: resb 128
od_res:     resq 1
od_b20:     resb 20
od_out:     resb 256
od_tag:     resb 4096
od_tbl:     resb 2048
od_line:    resb 256
od_put_ctx: resq 2
od_put_len: resq 1
od_put_bin: resb 65536
od_put_idx: resb 4096
od_htbl:    resb 6144
od_queue:   resb 1808
od_tbuf:    resq 1
od_sbuf:    resb 24
od_ibuf:    resb 256
od_ires:    resq 3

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


    ; Callback чтения тела для odb_get_hashed: rdi = контекст (тело),
    ; rsi = смещение, rdx = буфер, rcx = длина -> rax = сколько прочитано.
    ; Стоит перед первым использованием, чтобы ссылка была назад; прыжок
    ; через него обязателен — иначе поток исполнения провалится внутрь.
    jmp     .d_pk_start
.d_cb_copy:
    mov     rax, rcx
    xor     r8, r8
.d_cb_loop:
    cmp     r8, rcx
    jae     .d_cb_done
    lea     r9, [rsi + r8]
    mov     r10b, [rdi + r9]
    mov     [rdx + r8], r10b
    inc     r8
    jmp     .d_cb_loop
.d_cb_done:
    ret
.d_pk_start:

    ; ===== партия 5: pack, objmodel, refs, idxhash =====
    ; Раскладка совпадает с tools/a64diff.S: на каждый случай 8 байт кода
    ; возврата и следом ровно столько байт, сколько функция записала.
    extern pack_header
    extern pack_obj_header
    extern pack_entry
    extern pack_entry_delta
    extern pack_trailer
    extern obj_parse_header
    extern obj_header_encode
    extern sha_hex_to_bin
    extern sha_bin_to_hex
    extern commit_next_sha
    extern commit_tree_sha
    extern ref_name_valid
    extern ref_parse_loose
    extern ref_short_name
    extern refs_next_packed
    extern refs_find_packed
    extern odb_idx_parse_line
    extern idxhash_slot
    extern idx_line_end
    extern odb_idx_hash_build
    extern odb_idx_hash_find
    extern odb_get_hashed

    ; --- pack_header: 8 байт кода и 12 байт заголовка ---
    lea     rbx, [pack_hdr_tab]
    mov     r13, [pack_hdr_count]
    xor     rbp, rbp
.d_pkh:
    cmp     rbp, r13
    jae     .d_pkh_done
    imul    r14, rbp, 24
    add     r14, rbx
    mov     edi, [r14]
    lea     rsi, [buf_tmp]
    call    pack_header
    mov     [r12], rax
    add     r12, 8
    lea     rsi, [buf_tmp]
    mov     rcx, 12
    call    .copy_out
    inc     rbp
    jmp     .d_pkh
.d_pkh_done:

    ; --- pack_obj_header: 8 байт кода и байты заголовка ---
    lea     rbx, [pack_oh_tab]
    mov     r13, [pack_oh_count]
    xor     rbp, rbp
.d_poh:
    cmp     rbp, r13
    jae     .d_poh_done
    imul    r14, rbp, 32
    add     r14, rbx
    mov     edi, [r14]
    mov     esi, [r14 + 8]
    lea     rdx, [buf_tmp]
    call    pack_obj_header
    mov     [r12], rax
    add     r12, 8
    lea     rsi, [buf_tmp]
    mov     rcx, rax
    call    .copy_out
    inc     rbp
    jmp     .d_poh
.d_poh_done:

    ; --- pack_entry: 8 байт кода и байты записи ---
    lea     rbx, [pack_entry_tab]
    mov     r13, [pack_entry_count]
    xor     rbp, rbp
.d_pke:
    cmp     rbp, r13
    jae     .d_pke_done
    imul    r14, rbp, 48
    add     r14, rbx
    mov     edi, [r14]
    mov     esi, [r14 + 8]
    mov     rdx, [r14 + 16]
    lea     rcx, [buf_tmp]
    call    pack_entry
    mov     [r12], rax
    add     r12, 8
    lea     rsi, [buf_tmp]
    mov     rcx, rax
    call    .copy_out
    inc     rbp
    jmp     .d_pke
.d_pke_done:

    ; --- pack_entry_delta: 8 байт кода и байты записи ---
    lea     rbx, [pack_delta_tab]
    mov     r13, [pack_delta_count]
    xor     rbp, rbp
.d_pkd:
    cmp     rbp, r13
    jae     .d_pkd_done
    imul    r14, rbp, 48
    add     r14, rbx
    mov     edi, [r14]
    mov     esi, [r14 + 8]
    mov     rdx, [r14 + 16]
    lea     rcx, [buf_tmp]
    call    pack_entry_delta
    mov     [r12], rax
    add     r12, 8
    lea     rsi, [buf_tmp]
    mov     rcx, rax
    call    .copy_out
    inc     rbp
    jmp     .d_pkd
.d_pkd_done:

    ; --- pack_trailer: 8 байт кода и 20 байт SHA-1 ---
    lea     rbx, [pack_trailer_tab]
    mov     r13, [pack_trailer_count]
    xor     rbp, rbp
.d_pkt:
    cmp     rbp, r13
    jae     .d_pkt_done
    imul    r14, rbp, 32
    add     r14, rbx
    mov     rdi, [r14]
    mov     rsi, [r14 + 8]
    lea     rdx, [buf_tmp]
    call    pack_trailer
    mov     [r12], rax
    add     r12, 8
    lea     rsi, [buf_tmp]
    mov     rcx, 20
    call    .copy_out
    inc     rbp
    jmp     .d_pkt
.d_pkt_done:

    ; --- obj_parse_header: 8 байт типа и 8 байт смещения тела ---
    lea     rbx, [om_parse_tab]
    mov     r13, [om_parse_count]
    xor     rbp, rbp
.d_oph:
    cmp     rbp, r13
    jae     .d_oph_done
    imul    r14, rbp, 32
    add     r14, rbx
    mov     rdi, [r14]
    mov     rsi, [r14 + 8]
    call    obj_parse_header
    mov     [r12], rax
    mov     [r12 + 8], rdx
    add     r12, 16
    inc     rbp
    jmp     .d_oph
.d_oph_done:

    ; --- obj_header_encode: 8 байт кода и байты заголовка ---
    lea     rbx, [om_encode_tab]
    mov     r13, [om_encode_count]
    xor     rbp, rbp
.d_ohe:
    cmp     rbp, r13
    jae     .d_ohe_done
    imul    r14, rbp, 32
    add     r14, rbx
    mov     edi, [r14]
    mov     esi, [r14 + 8]
    lea     rdx, [buf_tmp]
    call    obj_header_encode
    mov     [r12], rax
    add     r12, 8
    lea     rsi, [buf_tmp]
    mov     rcx, rax
    call    .copy_out
    inc     rbp
    jmp     .d_ohe
.d_ohe_done:

    ; --- sha_hex_to_bin: 8 байт кода и 20 байт буфера ---
    lea     rbx, [om_h2b_tab]
    mov     r13, [om_h2b_count]
    xor     rbp, rbp
.d_h2b:
    cmp     rbp, r13
    jae     .d_h2b_done
    imul    r14, rbp, 24
    add     r14, rbx
    xor     eax, eax
    mov     [buf_tmp], rax
    mov     [buf_tmp + 8], rax
    mov     [buf_tmp + 16], eax
    mov     rdi, [r14]
    lea     rsi, [buf_tmp]
    call    sha_hex_to_bin
    mov     [r12], rax
    add     r12, 8
    lea     rsi, [buf_tmp]
    mov     rcx, 20
    call    .copy_out
    inc     rbp
    jmp     .d_h2b
.d_h2b_done:

    ; --- sha_bin_to_hex: 8 байт кода и 40 байт буфера ---
    lea     rbx, [om_b2h_tab]
    mov     r13, [om_b2h_count]
    xor     rbp, rbp
.d_b2h:
    cmp     rbp, r13
    jae     .d_b2h_done
    imul    r14, rbp, 16
    add     r14, rbx
    mov     rdi, [r14]
    lea     rsi, [buf_tmp]
    call    sha_bin_to_hex
    mov     [r12], rax
    add     r12, 8
    lea     rsi, [buf_tmp]
    mov     rcx, 40
    call    .copy_out
    inc     rbp
    jmp     .d_b2h
.d_b2h_done:

    ; --- commit_next_sha: флаг, тип и 40 hex, затем курсор-ограничитель ---
    lea     rbx, [om_cns_tab]
    mov     r13, [om_cns_count]
    xor     rbp, rbp
.d_cns_body:
    cmp     rbp, r13
    jae     .d_cns_done
    imul    r14, rbp, 40
    add     r14, rbx
    xor     r15, r15
.d_cns_field:
    mov     rdi, [r14]
    mov     rsi, [r14 + 8]
    mov     rdx, r15
    call    commit_next_sha
    test    rax, rax
    jz      .d_cns_end
    mov     r15, rdx
    mov     qword [r12], 1
    add     r12, 8
    mov     [r12], r8
    add     r12, 8
    mov     rsi, rax
    mov     rcx, 40
    call    .copy_out
    jmp     .d_cns_field
.d_cns_end:
    mov     qword [r12], 0
    add     r12, 8
    mov     [r12], rdx
    add     r12, 8
    inc     rbp
    jmp     .d_cns_body
.d_cns_done:

    ; --- commit_tree_sha: 8 байт кода и 20 байт буфера ---
    lea     rbx, [om_cts_tab]
    mov     r13, [om_cts_count]
    xor     rbp, rbp
.d_cts:
    cmp     rbp, r13
    jae     .d_cts_done
    imul    r14, rbp, 32
    add     r14, rbx
    xor     eax, eax
    mov     [buf_tmp], rax
    mov     [buf_tmp + 8], rax
    mov     [buf_tmp + 16], eax
    mov     rdi, [r14]
    mov     rsi, [r14 + 8]
    lea     rdx, [buf_tmp]
    call    commit_tree_sha
    mov     [r12], rax
    add     r12, 8
    lea     rsi, [buf_tmp]
    mov     rcx, 20
    call    .copy_out
    inc     rbp
    jmp     .d_cts
.d_cts_done:

    ; --- ref_name_valid: 8 байт ответа ---
    lea     rbx, [rf_nv_tab]
    mov     r13, [rf_nv_count]
    xor     rbp, rbp
.d_rnv:
    cmp     rbp, r13
    jae     .d_rnv_done
    imul    r14, rbp, 24
    add     r14, rbx
    mov     rdi, [r14]
    mov     rsi, [r14 + 8]
    call    ref_name_valid
    mov     [r12], rax
    add     r12, 8
    inc     rbp
    jmp     .d_rnv
.d_rnv_done:

    ; --- ref_parse_loose: 8 байт кода, затем значение ---
    lea     rbx, [rf_pl_tab]
    mov     r13, [rf_pl_count]
    xor     rbp, rbp
.d_rpl:
    cmp     rbp, r13
    jae     .d_rpl_done
    imul    r14, rbp, 40
    add     r14, rbx
    xor     eax, eax
    mov     [buf_tmp], rax
    mov     [buf_tmp + 8], rax
    mov     [buf_tmp + 16], eax
    mov     rdi, [r14]
    mov     rsi, [r14 + 8]
    lea     rdx, [buf_tmp]
    call    ref_parse_loose
    mov     [r12], rax
    add     r12, 8
    test    rax, rax
    jz      .d_rpl_next
    cmp     rax, 1
    jne     .d_rpl_sym
    lea     rsi, [buf_tmp]
    mov     rcx, 20
    call    .copy_out
    jmp     .d_rpl_next
.d_rpl_sym:
    mov     rsi, rcx
    mov     rcx, r8
    call    .copy_out
.d_rpl_next:
    inc     rbp
    jmp     .d_rpl
.d_rpl_done:

    ; --- ref_short_name: 8 байт флага, смещение и длина компонента ---
    lea     rbx, [rf_sn_tab]
    mov     r13, [rf_sn_count]
    xor     rbp, rbp
.d_rsn:
    cmp     rbp, r13
    jae     .d_rsn_done
    imul    r14, rbp, 40
    add     r14, rbx
    mov     rdi, [r14]
    mov     rsi, [r14 + 8]
    call    ref_short_name
    test    rax, rax
    jz      .d_rsn_none
    sub     rax, [r14]
    mov     [r12], rax
    mov     [r12 + 8], rdx
    add     r12, 16
    jmp     .d_rsn_next
.d_rsn_none:
    mov     qword [r12], 0
    mov     qword [r12 + 8], 0
    add     r12, 16
.d_rsn_next:
    inc     rbp
    jmp     .d_rsn
.d_rsn_done:

    ; --- refs_next_packed: флаг, смещение hex, смещение имени, длина ---
    lea     rbx, [rf_np_tab]
    mov     r13, [rf_np_count]
    xor     rbp, rbp
.d_rnp_body:
    cmp     rbp, r13
    jae     .d_rnp_done
    imul    r14, rbp, 32
    add     r14, rbx
    mov     r15, [r14]
    xor     r10, r10
.d_rnp_rec:
    mov     rdi, r15
    mov     rsi, [r14 + 8]
    mov     rdx, r10
    call    refs_next_packed
    test    rax, rax
    jz      .d_rnp_end
    mov     r10, rdx
    mov     qword [r12], 1
    add     r12, 8
    mov     rcx, rax
    sub     rcx, r15
    mov     [r12], rcx
    add     r12, 8
    mov     rcx, r8
    sub     rcx, r15
    mov     [r12], rcx
    add     r12, 8
    mov     [r12], r9
    add     r12, 8
    jmp     .d_rnp_rec
.d_rnp_end:
    mov     qword [r12], 0
    add     r12, 8
    inc     rbp
    jmp     .d_rnp_body
.d_rnp_done:

    ; --- refs_find_packed: 8 байт кода, при находке три поля результата ---
    lea     rbx, [rf_find_tab]
    mov     r13, [rf_find_count]
    xor     rbp, rbp
.d_rfp:
    cmp     rbp, r13
    jae     .d_rfp_done
    imul    r14, rbp, 64
    add     r14, rbx
    mov     rax, [r14]
    mov     [buf_req], rax
    mov     rax, [r14 + 8]
    mov     [buf_req + 8], rax
    mov     rax, [r14 + 16]
    mov     [buf_req + 16], rax
    mov     rax, [r14 + 24]
    mov     [buf_req + 24], rax
    lea     rax, [buf_res]
    mov     [buf_req + 32], rax
    lea     rdi, [buf_req]
    call    refs_find_packed
    mov     [r12], rax
    add     r12, 8
    cmp     rax, 1
    jne     .d_rfp_next
    mov     rcx, [r14]
    mov     rax, [buf_res]
    sub     rax, rcx
    mov     [r12], rax
    add     r12, 8
    mov     rax, [buf_res + 8]
    sub     rax, rcx
    mov     [r12], rax
    add     r12, 8
    mov     rax, [buf_res + 16]
    mov     [r12], rax
    add     r12, 8
.d_rfp_next:
    inc     rbp
    jmp     .d_rfp
.d_rfp_done:

    ; --- odb_idx_parse_line: флаг, тип, смещение, размер ---
    lea     rbx, [rf_idx_tab]
    mov     r13, [rf_idx_count]
    xor     rbp, rbp
.d_ixl:
    cmp     rbp, r13
    jae     .d_ixl_done
    imul    r14, rbp, 48
    add     r14, rbx
    mov     rdi, [r14]
    mov     rsi, [r14 + 8]
    add     rsi, rdi
    call    odb_idx_parse_line
    test    rax, rax
    jz      .d_ixl_none
    mov     qword [r12], 1
    add     r12, 8
    mov     [r12], rdx
    mov     [r12 + 8], rcx
    mov     [r12 + 16], r8
    add     r12, 24
    jmp     .d_ixl_next
.d_ixl_none:
    mov     qword [r12], 0
    add     r12, 8
.d_ixl_next:
    inc     rbp
    jmp     .d_ixl
.d_ixl_done:

    ; idxhash_slot и idx_line_end в этом ядре не экспортированы (внутренние
    ; помощники src/idxhash.asm), поэтому здесь их нет: прямой байтовой сверки
    ; для них не бывает, а через odb_idx_hash_build/find они проверяются ниже.
    ; --- сборка таблицы, поиск и чтение: фикстуры .idx ---
    lea     rbx, [ix_fix_tab]
    mov     r13, [ix_fix_count]
    xor     rbp, rbp
.d_ixf:
    cmp     rbp, r13
    jae     .d_ixf_done
    imul    r14, rbp, 88
    add     r14, rbx
    mov     rax, [r14]
    mov     [buf_req], rax
    mov     rax, [r14 + 8]
    mov     [buf_req + 8], rax
    lea     rax, [buf_table]
    mov     [buf_req + 16], rax
    mov     rax, [r14 + 32]
    mov     [buf_req + 24], rax
    lea     rdi, [buf_req]
    call    odb_idx_hash_build
    mov     [r12], rax
    add     r12, 8
    mov     ecx, [r14 + 32]
    mov     rax, 1
    shl     rax, cl
    shl     rax, 3
    lea     rsi, [buf_table]
    mov     rcx, rax
    call    .copy_out
    cmp     qword [r14 + 40], 0
    jl      .d_ixf_next

    ; поиск по таблице
    mov     rcx, [r14 + 56]
    mov     [cns_a], rcx             ; число запросов поиска
    mov     rax, [r14 + 48]
    mov     [cns_b], rax             ; их таблица
    mov     qword [cns_c], 0
.d_ixf_find:
    mov     rax, [cns_c]
    cmp     rax, [cns_a]
    jae     .d_ixf_find_done
    imul    rax, rax, 48
    add     rax, [cns_b]
    mov     [cns_d], rax
    mov     rcx, [r14 + 16]
    mov     [buf_req], rcx
    mov     rcx, [r14 + 24]
    mov     [buf_req + 8], rcx
    lea     rcx, [buf_table]
    mov     [buf_req + 16], rcx
    mov     rcx, [r14 + 32]
    mov     [buf_req + 24], rcx
    mov     r9, [cns_d]
    mov     rcx, [r9]
    mov     [buf_req + 32], rcx
    lea     rdi, [buf_req]
    call    odb_idx_hash_find
    mov     [r12], rax
    add     r12, 8
    cmp     rax, 1
    jne     .d_ixf_find_next
    mov     [r12], rdx
    mov     [r12 + 8], rcx
    mov     [r12 + 16], r8
    add     r12, 24
.d_ixf_find_next:
    inc     qword [cns_c]
    jmp     .d_ixf_find
.d_ixf_find_done:

    ; чтение объекта через таблицу
    mov     rcx, [r14 + 72]
    mov     [cns_a], rcx             ; число запросов чтения
    mov     rax, [r14 + 64]
    mov     [cns_b], rax             ; их таблица
    mov     qword [cns_c], 0
.d_ixf_get:
    mov     rax, [cns_c]
    cmp     rax, [cns_a]
    jae     .d_ixf_get_done
    imul    rax, rax, 48
    add     rax, [cns_b]
    mov     [cns_d], rax
    mov     rcx, [r14 + 16]
    mov     [buf_req], rcx
    mov     rcx, [r14 + 24]
    mov     [buf_req + 8], rcx
    mov     r9, [cns_d]
    mov     rcx, [r9]
    mov     [buf_req + 16], rcx
    lea     rcx, [.d_cb_copy]
    mov     [buf_req + 24], rcx
    mov     rcx, [r14 + 80]
    mov     [buf_req + 32], rcx
    lea     rcx, [buf_dup]
    mov     [buf_req + 40], rcx
    mov     rcx, [r9 + 16]
    mov     [buf_req + 48], rcx
    lea     rcx, [buf_table]
    mov     [buf_req + 56], rcx
    mov     rcx, [r14 + 32]
    mov     [buf_req + 64], rcx
    lea     rdi, [buf_req]
    call    odb_get_hashed
    mov     [r12], rax
    add     r12, 8
    test    rax, rax
    jle     .d_ixf_get_next
    mov     rcx, rax
    lea     rsi, [buf_dup]
    call    .copy_out
.d_ixf_get_next:
    inc     qword [cns_c]
    jmp     .d_ixf_get
.d_ixf_get_done:
.d_ixf_next:
    inc     rbp
    jmp     .d_ixf
.d_ixf_done:

    ; --- packread: заголовок пака ---
    lea     rbx, [pr_hdr_tab]
    mov     r13, [pr_hdr_count]
    xor     rbp, rbp
.d_prh:
    cmp     rbp, r13
    jae     .d_prh_done
    mov     r15, rbp
    imul    r15, 40
    add     r15, rbx
    mov     rdi, [r15]
    mov     rsi, [r15 + 8]
    call    pack_read_header
    mov     [r12], rax
    add     r12, 8
    test    rax, rax
    jz      .d_prh_next
    mov     [r12], rdx
    mov     [r12 + 8], rcx
    add     r12, 16
.d_prh_next:
    inc     rbp
    jmp     .d_prh
.d_prh_done:

    ; --- packread: заголовок записи ---
    lea     rbx, [pr_nh_tab]
    mov     r13, [pr_nh_count]
    xor     rbp, rbp
.d_prn:
    cmp     rbp, r13
    jae     .d_prn_done
    mov     r15, rbp
    imul    r15, 56
    add     r15, rbx
    mov     rdi, [r15]
    mov     rsi, [r15 + 8]
    add     rsi, rdi
    mov     rdx, [r15 + 16]
    add     rdx, rdi
    call    pack_next_header
    mov     [r12], rax
    add     r12, 8
    test    rax, rax
    jz      .d_prn_next
    mov     [r12], r8
    mov     [r12 + 8], rcx
    sub     rdx, rdi
    mov     [r12 + 16], rdx
    add     r12, 24
.d_prn_next:
    inc     rbp
    jmp     .d_prn
.d_prn_done:

    ; --- packread: расстояние OFS_DELTA ---
    lea     rbx, [pr_ofs_tab]
    mov     r13, [pr_ofs_count]
    xor     rbp, rbp
.d_pro:
    cmp     rbp, r13
    jae     .d_pro_done
    mov     r15, rbp
    imul    r15, 48
    add     r15, rbx
    mov     rdi, [r15]
    mov     rsi, [r15 + 8]
    add     rsi, rdi
    mov     rdx, [r15 + 16]
    add     rdx, rdi
    call    pack_read_ofs
    mov     [r12], rax
    add     r12, 8
    test    rax, rax
    jz      .d_pro_next
    mov     [r12], rcx
    sub     rdx, rdi
    mov     [r12 + 8], rdx
    add     r12, 16
.d_pro_next:
    inc     rbp
    jmp     .d_pro
.d_pro_done:

    ; --- packread: SHA базы REF_DELTA ---
    lea     rbx, [pr_ref_tab]
    mov     r13, [pr_ref_count]
    xor     rbp, rbp
.d_prr:
    cmp     rbp, r13
    jae     .d_prr_done
    mov     r15, rbp
    imul    r15, 48
    add     r15, rbx
    mov     rdi, [r15]
    mov     rsi, [r15 + 8]
    add     rsi, rdi
    mov     rdx, [r15 + 16]
    add     rdx, rdi
    call    pack_read_ref_delta
    mov     [r12], rax
    add     r12, 8
    test    rax, rax
    jz      .d_prr_next
    sub     r9, rdi
    mov     [r12], r9
    sub     rdx, rdi
    mov     [r12 + 8], rdx
    add     r12, 16
.d_prr_next:
    inc     rbp
    jmp     .d_prr
.d_prr_done:

    ; --- packread: разжатие тела записи ---
    lea     rbx, [pr_inf_tab]
    mov     r13, [pr_inf_count]
    xor     rbp, rbp
.d_pri:
    cmp     rbp, r13
    jae     .d_pri_done
    mov     r15, rbp
    imul    r15, 72
    add     r15, rbx
    mov     rdi, [r15]
    mov     rsi, [r15 + 16]
    add     rsi, rdi
    mov     rdx, [r15 + 24]
    add     rdx, rdi
    lea     rcx, [od_gbuf]
    mov     r8, [r15 + 32]
    mov     [cns_a], rdi
    call    pack_inflate_entry
    mov     rdi, [cns_a]
    mov     [r12], rax
    add     r12, 8
    test    rax, rax
    js      .d_pri_next
    mov     rcx, r9
    sub     rcx, rdi
    mov     [r12], rcx
    add     r12, 8
    mov     rcx, rax
    lea     rsi, [od_gbuf]
    call    .copy_out
.d_pri_next:
    inc     rbp
    jmp     .d_pri
.d_pri_done:


    ; --- odb: перечисление записей дерева ---
    lea     rbx, [od_tne_tab]
    mov     r13, [od_tne_count]
    xor     rbp, rbp
.d_tne:
    cmp     rbp, r13
    jae     .d_tne_done
    mov     r15, rbp
    imul    r15, 72
    add     r15, rbx
    mov     rdi, [r15]
    mov     rsi, [r15 + 8]
    mov     rdx, [r15 + 16]
    test    rdx, rdx
    jz      .d_tne_call
    add     rdx, rdi
.d_tne_call:
    mov     [cns_a], rdi
    call    tree_next_entry
    mov     rdi, [cns_a]
    cmp     rax, -1
    je      .d_tne_bad
    test    rax, rax
    jz      .d_tne_none
    sub     rax, rdi
    mov     [r12], rax
    mov     [r12 + 8], rcx
    mov     [r12 + 16], r8
    sub     r9, rdi
    mov     [r12 + 24], r9
    sub     rdx, rdi
    mov     [r12 + 32], rdx
    add     r12, 40
    jmp     .d_tne_next
.d_tne_none:
    mov     qword [r12], 0
    add     r12, 8
    jmp     .d_tne_next
.d_tne_bad:
    mov     qword [r12], -1
    add     r12, 8
.d_tne_next:
    inc     rbp
    jmp     .d_tne
.d_tne_done:

    ; --- odb: поиск записи дерева ---
    lea     rbx, [od_tfe_tab]
    mov     r13, [od_tfe_count]
    xor     rbp, rbp
.d_tfe:
    cmp     rbp, r13
    jae     .d_tfe_done
    mov     r15, rbp
    imul    r15, 56
    add     r15, rbx
    mov     rdi, [r15]
    mov     [cns_a], rdi
    mov     rsi, [r15 + 8]
    mov     rdx, [r15 + 16]
    mov     rcx, [r15 + 24]
    call    tree_find_entry
    mov     rdi, [cns_a]
    mov     [r12], rax
    add     r12, 8
    cmp     rax, 1
    jne     .d_tfe_next
    mov     [r12], r8
    sub     r9, rdi
    mov     [r12 + 8], r9
    add     r12, 16
.d_tfe_next:
    inc     rbp
    jmp     .d_tfe
.d_tfe_done:

    ; --- odb: поле annotated tag ---
    lea     rbx, [od_tgf_tab]
    mov     r13, [od_tgf_count]
    xor     rbp, rbp
.d_tgf:
    cmp     rbp, r13
    jae     .d_tgf_done
    mov     r15, rbp
    imul    r15, 56
    add     r15, rbx
    mov     rdi, [r15]
    mov     [cns_a], rdi
    mov     rsi, [r15 + 8]
    mov     rdx, [r15 + 16]
    mov     rcx, [r15 + 24]
    call    tag_field
    mov     rdi, [cns_a]
    test    rax, rax
    jz      .d_tgf_none
    mov     qword [r12], 1
    sub     rax, rdi
    mov     [r12 + 8], rax
    mov     [r12 + 16], r8
    add     r12, 24
    jmp     .d_tgf_next
.d_tgf_none:
    mov     qword [r12], 0
    add     r12, 8
.d_tgf_next:
    inc     rbp
    jmp     .d_tgf
.d_tgf_done:

    ; --- odb: цель annotated tag ---
    lea     rbx, [od_tt_tab]
    mov     r13, [od_tt_count]
    xor     rbp, rbp
.d_tt:
    cmp     rbp, r13
    jae     .d_tt_done
    mov     r15, rbp
    imul    r15, 48
    add     r15, rbx
    mov     rax, [r15]
    mov     [od_scratch], rax
    mov     rax, [r15 + 8]
    mov     [od_scratch + 8], rax
    lea     rax, [od_b20]
    mov     [od_scratch + 16], rax
    lea     rdi, [od_scratch]
    call    tag_target
    mov     [r12], rax
    add     r12, 8
    cmp     rax, 1
    jne     .d_tt_next
    mov     [r12], rdx
    add     r12, 8
    lea     rsi, [od_b20]
    mov     rcx, 20
    call    .copy_out
.d_tt_next:
    inc     rbp
    jmp     .d_tt
.d_tt_done:

    ; --- odb: поиск 40 hex в objects.idx ---
    lea     rbx, [od_oif_tab]
    mov     r13, [od_oif_count]
    xor     rbp, rbp
.d_oif:
    cmp     rbp, r13
    jae     .d_oif_done
    mov     r15, rbp
    imul    r15, 56
    add     r15, rbx
    mov     rdi, [r15]
    mov     rsi, [r15 + 8]
    mov     rdx, [r15 + 16]
    call    odb_idx_find
    mov     [r12], rax
    add     r12, 8
    cmp     rax, 1
    jne     .d_oif_next
    mov     [r12], rdx
    mov     [r12 + 8], rcx
    mov     [r12 + 16], r8
    add     r12, 24
.d_oif_next:
    inc     rbp
    jmp     .d_oif
.d_oif_done:

    ; --- odb: поиск в .idx пака v2 ---
    lea     rbx, [od_gif_tab]
    mov     r13, [od_gif_count]
    xor     rbp, rbp
.d_gif:
    cmp     rbp, r13
    jae     .d_gif_done
    mov     r15, rbp
    imul    r15, 48
    add     r15, rbx
    mov     rdi, [r15]
    mov     rsi, [r15 + 8]
    mov     rdx, [r15 + 16]
    call    odb_gitidx_find
    mov     [r12], rax
    add     r12, 8
    cmp     rax, 1
    jne     .d_gif_next
    mov     [r12], r8
    mov     [r12 + 8], r9
    add     r12, 16
.d_gif_next:
    inc     rbp
    jmp     .d_gif
.d_gif_done:

    ; --- odb: диапазон имён .idx по префиксу ---
    lea     rbx, [od_gipr_tab]
    mov     r13, [od_gipr_count]
    xor     rbp, rbp
.d_gipr:
    cmp     rbp, r13
    jae     .d_gipr_done
    mov     r15, rbp
    imul    r15, 64
    add     r15, rbx
    mov     rdi, [r15]
    mov     rsi, [r15 + 8]
    mov     rdx, [r15 + 16]
    mov     rcx, [r15 + 24]
    call    odb_gitidx_prefix_range
    mov     [r12], rax
    mov     [r12 + 8], r8
    mov     [r12 + 16], r9
    mov     [r12 + 24], rdx
    add     r12, 32
    inc     rbp
    jmp     .d_gipr
.d_gipr_done:

    ; --- odb: кратчайший однозначный префикс по objects.idx ---
    lea     rbx, [od_su_tab]
    mov     r13, [od_su_count]
    xor     rbp, rbp
.d_su:
    cmp     rbp, r13
    jae     .d_su_done
    mov     r15, rbp
    imul    r15, 40
    add     r15, rbx
    mov     rax, [r15]
    mov     [od_scratch], rax
    mov     rax, [r15 + 8]
    mov     [od_scratch + 8], rax
    mov     rax, [r15 + 16]
    mov     [od_scratch + 16], rax
    lea     rax, [od_res]
    mov     [od_scratch + 24], rax
    lea     rdi, [od_scratch]
    call    odb_shortest_unique
    mov     [r12], rax
    mov     rax, [od_res]
    mov     [r12 + 8], rax
    add     r12, 16
    inc     rbp
    jmp     .d_su
.d_su_done:

    ; --- odb: совпадения префикса в objects.idx ---
    lea     rbx, [od_fp_tab]
    mov     r13, [od_fp_count]
    xor     rbp, rbp
.d_fp:
    cmp     rbp, r13
    jae     .d_fp_done
    mov     r15, rbp
    imul    r15, 56
    add     r15, rbx
    mov     rax, [r15]
    mov     [od_scratch], rax
    mov     rax, [r15 + 8]
    mov     [od_scratch + 8], rax
    mov     rax, [r15 + 16]
    mov     [od_scratch + 16], rax
    mov     rax, [r15 + 24]
    mov     [od_scratch + 24], rax
    lea     rax, [od_b20]
    mov     [od_scratch + 32], rax
    lea     rdi, [od_scratch]
    call    odb_find_prefix
    mov     [r12], rax
    add     r12, 8
    cmp     rax, 1
    jne     .d_fp_next
    lea     rsi, [od_b20]
    mov     rcx, 20
    call    .copy_out
.d_fp_next:
    inc     rbp
    jmp     .d_fp
.d_fp_done:

    ; --- odb: кандидаты по префиксу в отсортированном наборе ---
    lea     rbx, [od_pc_tab]
    mov     r13, [od_pc_count]
    xor     rbp, rbp
.d_pc:
    cmp     rbp, r13
    jae     .d_pc_done
    mov     r15, rbp
    imul    r15, 72
    add     r15, rbx
    mov     rax, [r15]
    mov     [od_scratch], rax
    mov     rax, [r15 + 8]
    mov     [od_scratch + 8], rax
    mov     rax, [r15 + 16]
    mov     [od_scratch + 16], rax
    mov     rax, [r15 + 24]
    mov     [od_scratch + 24], rax
    lea     rax, [od_out]
    mov     [od_scratch + 32], rax
    mov     rax, [r15 + 40]
    mov     [od_scratch + 40], rax
    lea     rdi, [od_scratch]
    call    odb_prefix_candidates
    mov     [r12], rax
    add     r12, 8
    test    rax, rax
    jle     .d_pc_next
    mov     rcx, rax
    imul    rcx, 20
    lea     rsi, [od_out]
    call    .copy_out
.d_pc_next:
    inc     rbp
    jmp     .d_pc
.d_pc_done:

    ; --- odb: кратчайший префикс по набору ключей ---
    lea     rbx, [od_sp_tab]
    mov     r13, [od_sp_count]
    xor     rbp, rbp
.d_sp:
    cmp     rbp, r13
    jae     .d_sp_done
    mov     r15, rbp
    imul    r15, 40
    add     r15, rbx
    mov     rax, [r15]
    mov     [od_scratch], rax
    mov     rax, [r15 + 8]
    mov     [od_scratch + 8], rax
    mov     rax, [r15 + 16]
    mov     [od_scratch + 16], rax
    lea     rax, [od_res]
    mov     [od_scratch + 24], rax
    lea     rdi, [od_scratch]
    call    odb_shortest_prefix
    mov     [r12], rax
    mov     rax, [od_res]
    mov     [r12 + 8], rax
    add     r12, 16
    inc     rbp
    jmp     .d_sp
.d_sp_done:


    ; --- odbio: число строк индекса ---
    lea     rbx, [ob_open_tab]
    mov     r13, [ob_open_count]
    xor     rbp, rbp
.d_obo:
    cmp     rbp, r13
    jae     .d_obo_done
    mov     r15, rbp
    imul    r15, 24
    add     r15, rbx
    mov     rax, [r15]
    mov     [od_scratch], rax
    mov     rax, [r15 + 8]
    mov     [od_scratch + 8], rax
    lea     rdi, [od_scratch]
    call    odb_open
    mov     [r12], rax
    add     r12, 8
    inc     rbp
    jmp     .d_obo
.d_obo_done:

    ; --- odbio: чтение объекта ---
    lea     rbx, [ob_get_tab]
    mov     r13, [ob_get_count]
    xor     rbp, rbp
.d_obg:
    cmp     rbp, r13
    jae     .d_obg_done
    mov     r15, rbp
    imul    r15, 72
    add     r15, rbx
    mov     rax, [r15]
    mov     [od_scratch], rax
    mov     rax, [r15 + 8]
    mov     [od_scratch + 8], rax
    mov     rax, [r15 + 16]
    mov     [od_scratch + 16], rax
    mov     rax, [r15 + 24]
    mov     [od_scratch + 24], rax
    mov     rax, [r15 + 32]
    mov     [od_scratch + 32], rax
    lea     rax, [od_gbuf]
    mov     [od_scratch + 40], rax
    mov     rax, [r15 + 40]
    mov     [od_scratch + 48], rax
    lea     rdi, [od_scratch]
    call    odb_get
    mov     [r12], rax
    add     r12, 8
    test    rax, rax
    jle     .d_obg_next
    mov     rcx, rax
    lea     rsi, [od_gbuf]
    call    .copy_out
.d_obg_next:
    inc     rbp
    jmp     .d_obg
.d_obg_done:

    ; --- odbio: SHA-1 объекта git ---
    lea     rbx, [ob_sha_tab]
    mov     r13, [ob_sha_count]
    xor     rbp, rbp
.d_obs:
    cmp     rbp, r13
    jae     .d_obs_done
    mov     r15, rbp
    imul    r15, 48
    add     r15, rbx
    mov     eax, [r15]
    mov     [od_scratch], rax
    mov     rax, [r15 + 8]
    mov     [od_scratch + 8], rax
    mov     rax, [r15 + 16]
    mov     [od_scratch + 16], rax
    lea     rax, [od_b20]
    mov     [od_scratch + 24], rax
    lea     rdi, [od_scratch]
    call    object_sha
    mov     [r12], rax
    add     r12, 8
    cmp     rax, 1
    jne     .d_obs_next
    lea     rsi, [od_b20]
    mov     rcx, 20
    call    .copy_out
.d_obs_next:
    inc     rbp
    jmp     .d_obs
.d_obs_done:

    ; --- odbio: запись объекта ---
    lea     rbx, [ob_put_tab]
    mov     r13, [ob_put_count]
    xor     rbp, rbp
.d_obp:
    cmp     rbp, r13
    jae     .d_obp_done
    mov     r15, rbp
    imul    r15, 72
    add     r15, rbx
    call    .reset_put
    mov     eax, [r15]
    mov     [od_scratch], rax
    mov     rax, [r15 + 8]
    mov     [od_scratch + 8], rax
    mov     rax, [r15 + 16]
    mov     [od_scratch + 16], rax
    lea     rax, [od_cb_put]
    mov     [od_scratch + 24], rax
    lea     rax, [od_put_ctx]
    mov     [od_scratch + 32], rax
    lea     rax, [od_cb_line]
    mov     [od_scratch + 40], rax
    lea     rax, [od_line]
    mov     [od_scratch + 48], rax
    mov     rax, [r15 + 24]
    mov     [od_scratch + 56], rax
    lea     rdi, [od_scratch]
    call    odb_put
    mov     [r12], rax
    add     r12, 8
    cmp     rax, 1
    jne     .d_obp_next
    mov     rcx, [r15 + 48]
    mov     [r12], rcx
    add     r12, 8
    lea     rsi, [od_line]
    call    .copy_out
    mov     rcx, [r15 + 64]
    mov     [r12], rcx
    add     r12, 8
    lea     rsi, [od_put_bin]
    call    .copy_out
.d_obp_next:
    inc     rbp
    jmp     .d_obp
.d_obp_done:


    ; --- history: следующий родитель коммита ---
    lea     rbx, [hi_cnp_tab]
    mov     r13, [hi_cnp_count]
    xor     rbp, rbp
.d_cnp:
    cmp     rbp, r13
    jae     .d_cnp_done
    mov     r15, rbp
    imul    r15, 48
    add     r15, rbx
    mov     rdi, [r15]
    mov     [cns_a], rdi
    mov     rsi, [r15 + 8]
    mov     rdx, [r15 + 16]
    call    commit_next_parent
    mov     rdi, [cns_a]
    test    rax, rax
    jz      .d_cnp_none
    sub     rax, rdi
    mov     [r12], rax
    add     r12, 8
    jmp     .d_cnp_cur
.d_cnp_none:
    mov     qword [r12], 0
    add     r12, 8
.d_cnp_cur:
    mov     [r12], rdx
    add     r12, 8
    inc     rbp
    jmp     .d_cnp
.d_cnp_done:

    ; --- history: время коммитера ---
    lea     rbx, [hi_cct_tab]
    mov     r13, [hi_cct_count]
    xor     rbp, rbp
.d_cct:
    cmp     rbp, r13
    jae     .d_cct_done
    mov     r15, rbp
    imul    r15, 24
    add     r15, rbx
    mov     rdi, [r15]
    mov     rsi, [r15 + 8]
    call    commit_committer_time
    mov     [r12], rax
    add     r12, 8
    inc     rbp
    jmp     .d_cct
.d_cct_done:

    ; --- history: секунды и пояс из строки идентичности ---
    lea     rbx, [hi_it_tab]
    mov     r13, [hi_it_count]
    xor     rbp, rbp
.d_ith:
    cmp     rbp, r13
    jae     .d_ith_done
    mov     r15, rbp
    imul    r15, 64
    add     r15, rbx
    mov     rax, [r15]
    mov     [od_scratch], rax
    mov     rax, [r15 + 8]
    mov     [od_scratch + 8], rax
    mov     rax, [r15 + 16]
    mov     [od_scratch + 16], rax
    mov     rax, [r15 + 24]
    mov     [od_scratch + 24], rax
    lea     rax, [od_ires]
    mov     [od_scratch + 32], rax
    mov     qword [od_ires], 0
    mov     qword [od_ires + 8], 0
    mov     qword [od_ires + 16], 0
    lea     rdi, [od_scratch]
    call    ident_time
    mov     [r12], rax
    add     r12, 8
    cmp     rax, 1
    jne     .d_ith_next
    mov     rax, [od_ires]
    mov     [r12], rax
    mov     rax, [od_ires + 8]
    mov     [r12 + 8], rax
    mov     rax, [od_ires + 16]
    mov     [r12 + 16], rax
    add     r12, 24
.d_ith_next:
    inc     rbp
    jmp     .d_ith
.d_ith_done:

    ; --- history: календарный текст ---
    lea     rbx, [hi_ic_tab]
    mov     r13, [hi_ic_count]
    xor     rbp, rbp
.d_ich:
    cmp     rbp, r13
    jae     .d_ich_done
    mov     r15, rbp
    imul    r15, 56
    add     r15, rbx
    mov     rax, [r15]
    mov     [od_scratch], rax
    mov     rax, [r15 + 8]
    mov     [od_scratch + 8], rax
    mov     rax, [r15 + 16]
    mov     [od_scratch + 16], rax
    lea     rax, [od_ibuf]
    mov     [od_scratch + 24], rax
    mov     qword [od_scratch + 32], 256
    mov     rax, [r15 + 24]
    mov     [od_scratch + 40], rax
    lea     rdi, [od_scratch]
    call    ident_calendar
    mov     [r12], rax
    add     r12, 8
    test    rax, rax
    js      .d_ich_next
    mov     rcx, rax
    lea     rsi, [od_ibuf]
    call    .copy_out
.d_ich_next:
    inc     rbp
    jmp     .d_ich
.d_ich_done:

    ; --- history: таблица «уже видели» ---
    lea     rbx, [hi_seen_tab]
    mov     r13, [hi_seen_count]
    xor     rbp, rbp
.d_seen:
    cmp     rbp, r13
    jae     .d_seen_done
    mov     r15, rbp
    imul    r15, 24
    add     r15, rbx
    call    .reset_hist
    mov     rax, [r15]
    mov     [cns_a], rax             ; число ключей
    mov     rax, [r15 + 8]
    mov     [cns_b], rax             ; ключи
    mov     qword [cns_c], 0
.d_seen_key:
    mov     rax, [cns_c]
    cmp     rax, [cns_a]
    jae     .d_seen_next
    imul    rax, 20
    add     rax, [cns_b]             ; ключ
    lea     rdx, [od_htbl]
    mov     [od_scratch], rdx
    mov     qword [od_scratch + 8], 8
    xor     rcx, rcx
.d_seen_copy:
    cmp     rcx, 20
    jae     .d_seen_ready
    mov     r8b, [rax + rcx]
    mov     [od_scratch + 16 + rcx], r8b
    inc     rcx
    jmp     .d_seen_copy
.d_seen_ready:
    lea     rdi, [od_scratch]
    call    hist_seen
    mov     [r12], rax
    add     r12, 8
    inc     qword [cns_c]
    jmp     .d_seen_key
.d_seen_next:
    inc     rbp
    jmp     .d_seen
.d_seen_done:

    ; --- history: очередь по дате ---
    lea     rbx, [hi_pq_tab]
    mov     r13, [hi_pq_count]
    xor     rbp, rbp
.d_pq:
    cmp     rbp, r13
    jae     .d_pq_done
    mov     r15, rbp
    imul    r15, 56
    add     r15, rbx
    call    .reset_hist
    mov     rax, [r15]
    mov     [cns_a], rax             ; сколько класть
    mov     rax, [r15 + 8]
    mov     [cns_b], rax             ; записи
    mov     qword [cns_c], 0
.d_pq_push:
    mov     rax, [cns_c]
    cmp     rax, [cns_a]
    jae     .d_pq_pops
    imul    rax, 28
    add     rax, [cns_b]
    mov     rcx, [rax]               ; время
    lea     rdi, [od_scratch]
    lea     rdx, [od_queue]
    mov     [od_scratch], rdx
    mov     [od_scratch + 8], rcx
    add     rax, 8
    xor     rcx, rcx
.d_pq_copy:
    cmp     rcx, 20
    jae     .d_pq_ready
    mov     r8b, [rax + rcx]
    mov     [od_scratch + 16 + rcx], r8b
    inc     rcx
    jmp     .d_pq_copy
.d_pq_ready:
    lea     rdi, [od_scratch]
    call    hist_pq_push
    mov     [r12], rax
    add     r12, 8
    inc     qword [cns_c]
    jmp     .d_pq_push
.d_pq_pops:
    mov     rax, [r15 + 16]
    mov     [cns_a], rax             ; сколько снимать
    mov     qword [cns_c], 0
.d_pq_pop:
    mov     rax, [cns_c]
    cmp     rax, [cns_a]
    jae     .d_pq_next
    lea     rax, [od_queue]
    mov     [od_scratch], rax
    lea     rax, [od_tbuf]
    mov     [od_scratch + 8], rax
    lea     rax, [od_sbuf]
    mov     [od_scratch + 16], rax
    lea     rdi, [od_scratch]
    call    hist_pq_pop
    mov     [r12], rax
    add     r12, 8
    cmp     rax, 1
    jne     .d_pq_pop_next
    mov     rax, [od_tbuf]
    mov     [r12], rax
    add     r12, 8
    lea     rsi, [od_sbuf]
    mov     rcx, 20
    call    .copy_out
.d_pq_pop_next:
    inc     qword [cns_c]
    jmp     .d_pq_pop
.d_pq_next:
    inc     rbp
    jmp     .d_pq
.d_pq_done:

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

.reset_put:
    lea     rax, [od_put_bin]
    mov     [od_put_ctx], rax
    mov     qword [od_put_ctx + 8], 0
    mov     qword [od_put_len], 0
    mov     qword [od_put_idx], 0
    ret

.reset_hist:
    lea     rdi, [od_htbl]
    mov     ecx, 768
    xor     eax, eax
    rep     stosq
    lea     rdi, [od_queue]
    mov     qword [rdi], 64
    mov     qword [rdi + 8], 0
    ret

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
%include "build/vectors_pack_nasm.inc"
%include "build/vectors_objmodel_nasm.inc"
%include "build/vectors_refs_nasm.inc"
%include "build/vectors_idxhash_nasm.inc"
%include "build/vectors_packread_nasm.inc"
%include "build/vectors_odb_nasm.inc"
%include "build/vectors_odbio_nasm.inc"
%include "build/vectors_history_nasm.inc"
section .text
od_cb:
    xor     r8, r8
.cb_loop:
    cmp     r8, rcx
    jae     .cb_done
    mov     r9, rsi
    add     r9, r8
    mov     al, [rdi + r9]
    mov     [rdx + r8], al
    inc     r8
    jmp     .cb_loop
.cb_done:
    mov     rax, rcx
    ret

; odmio-колбэки: не-локальные метки, объявлены после всех локальных.
section .text
od_cb_bad:
    mov     rax, -1
    ret
od_cb_put:
    mov     r8, [rdi]
    mov     r9, [rdi + 8]
    mov     r10, r9
    xor     r11, r11
.cptr_loop:
    cmp     r11, rdx
    jae     .cptr_done
    mov     r9, [rdi + 8]
    add     r9, r11
    mov     al, [rsi + r11]
    mov     [r8 + r9], al
    inc     r11
    jmp     .cptr_loop
.cptr_done:
    add     [rdi + 8], rdx
    mov     rax, r10
    ret
od_cb_line:
    lea     r8, [od_put_idx]
    mov     r9, [r8]
    xor     r10, r10
.cln_loop:
    cmp     r10, rdx
    jae     .cln_done
    mov     al, [rsi + r10]
    lea     r11, [r8 + 8]
    add     r11, r9
    mov     [r11 + r10], al
    inc     r10
    jmp     .cln_loop
.cln_done:
    add     [r8], rdx
    xor     eax, eax
    ret
