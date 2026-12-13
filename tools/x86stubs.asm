; Заглушки символов, нужных x86-64 ядру huff.asm, но не вызываемых
; драйвером дифференциала: драйвер трогает только huff_lengths и huff_codes,
; а nasm-объект huff.asm ссылается на функции deflate и цепочки LZ77.
; Значения таблиц нулевые — до них дело не доходит (вызовов нет).

default rel

global put_bits
global put_huff
global put_literal
global chain_find
global chain_insert
global chain_reset
global deflate_fixed
global best_len
global best_dist
global len_base
global len_extra
global dist_base
global dist_extra

section .text
put_bits:
put_huff:
put_literal:
chain_find:
chain_insert:
chain_reset:
deflate_fixed:
    ret

section .bss
best_len:   resd 1
best_dist:  resd 1
len_base:   resd 32
len_extra:  resd 32
dist_base:  resd 32
dist_extra: resd 32
