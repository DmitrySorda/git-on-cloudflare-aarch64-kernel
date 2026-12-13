# aarch64-kernel — порт ядра мини-гита на AArch64

Отдельный репозиторий (по решению владельца 2026-12-13): ядро мини-гита,
исходно написанное на NASM x86-64 в `git-on-cloudflare-nasm/src/`, переносится
на AArch64, чтобы мини-гит запускался не только на Linux x86-64.

Соглашения:
- контракты функций — те же, что в основном проекте (`docs/CONTRACT.md`
  основной репы): аргументы — первые четыре в x0..x3, результат в x0;
  callee-saved (x19–x28, fp, lr) не трогаются, если функция это не обещает;
- семантика и числа (SHA, CRC, Adler, дельты, zlib) обязаны совпадать с
  эталонами zlib/hashlib/binascii и с результатами x86-64 ядра;
- тесты — те же векторы, что строит `tools/vectors.py` основного проекта;
  прогон под `qemu-aarch64` (user-mode), без libc — только write/exit.

## Модули

| модуль | файл | символы | случаи в харнессе |
|--------|------|---------|-------------------|
| crc32 | `src/crc32.S` | `crc32_update`, `crc32_finish` | 16 |
| adler32 | `src/adler32.S` | `adler32_update` | 43 |
| sha1 | `src/sha1.S` | `sha1` | 33 |
| sha256 | `src/sha256.S` | `sha256` | 33 |
| b64 | `src/b64.S` | `b64_decode`, `b64_encode` | 93 |
| ofsdelta | `src/ofsdelta.S` | `ofs_delta_distance` | 23 |
| delta | `src/delta.S` | `delta_varint`, `delta_insert_instr`, `delta_copy_instr`, `delta_emit_copies`, `delta_flush_literals`, `delta_match_len`, `delta_hash4`, `delta_create`, `delta_apply`, `delta_varint_at` | 155 |
| huff (7а) | `src/huff.S` | `huff_lengths`, `huff_pick_min`, `huff_codes` | 48 |
| deflate (7б) | `src/deflate.S` | `deflate_fixed`, `deflate_dyn`, `deflate_dyn_lim`, `deflate_multi`, `put_bits`, `put_huff`, `put_literal`, `put_match`, `lz_tokenize`, `lz_token_body`, `count_tokens`, `build_clc`, `cost_fixed`, `cost_dynamic`, `emit_block`, `emit_dynamic`, `chain_*`, `hash_at` | 264 |
| inflate (7б) | `src/inflate.S` | `inflate`, `inflate_lim`, `get_bits`, `huff_decode`, `inf_fixed_tables`, `inf_dynamic_tables`, `inf_stored`, `inf_copy_match`, `inf_fast_build`, `inf_fast_decode`, `inf_peek`, `inf_skip` | 615 |
| pack (8) | `src/pack.S` | `pack_header`, `pack_obj_header`, `pack_entry`, `pack_entry_delta`, `pack_trailer`, `pack_consts` | 71 |
| objmodel (8) | `src/objmodel.S` | `obj_parse_header`, `obj_header_encode`, `sha_hex_to_bin`, `sha_bin_to_hex`, `commit_next_sha`, `commit_tree_sha` | 113 |
| refs (9а) | `src/refs.S` | `ref_name_valid`, `ref_parse_loose`, `ref_short_name`, `refs_next_packed`, `refs_find_packed`, `odb_idx_parse_line` | 152 |
| idxhash (9а) | `src/idxhash.S` | `odb_idx_hash_build`, `odb_idx_hash_find`, `odb_get_hashed`, `idxhash_slot`, `idx_line_end` | 80 |
| packread (9б) | `src/packread.S` | `pack_read_header`, `pack_next_header`, `pack_read_ofs`, `pack_read_ref_delta`, `pack_inflate_entry`, `packread_consts` | 178 |
| odb (9б) | `src/odb.S` | `tree_next_entry`, `tree_find_entry`, `tag_field`, `tag_target`, `odb_idx_find`, `odb_gitidx_find`, `odb_gitidx_prefix_range`, `odb_shortest_unique`, `odb_find_prefix`, `odb_prefix_candidates`, `odb_shortest_prefix`, `odb_resolve_deref` | 349 |
| odbio (9б) | `src/odbio.S` | `odb_open`, `odb_get`, `odb_put`, `object_sha` | 131 |
| history (9б) | `src/history.S` | `commit_next_parent`, `commit_committer_time`, `ident_time`, `ident_calendar`, `hist_seen`, `hist_pq_push`, `hist_pq_pop`, `ic_weekdays`, `ic_months` | 456 |
| capi (10) | `src/capi.S` | 21 обёртка `*_s` со структурным выходом (`odb_idx_find_s`, `tree_next_entry_s`, `ref_parse_loose_s`, `inflate_lim_s`, `obj_parse_header_s`, `odb_gitidx_find_s`, `pack_*_s`, `inflate_head_s`, `delta_varint_s` и др.) | 188 (C-тест `tests/capi.c`) |

Модуль 7 (huff + deflate + inflate) перенесён целиком: сжатие и разжатие
zlib-потоков на одних и тех же входах дают с x86-64 ядром одинаковые байты.
Модули 8 и 9а (pack, objmodel, refs, idxhash) перенесены в партии 5,
модуль 9б (packread, odb, odbio, history) — в партии 6: всего 18 модулей и
624 новых случая. Дифференциал с x86-64 ядром — **2 072 704 байта** (было
2 038 254); сверяются ещё и собранные паком байты (их принимает
`git index-pack`), правила имён (`git check-ref-format`), настоящие
packed-refs (`git pack-refs`), разбор настоящего пака (`git verify-pack -v`),
деревья (`git ls-tree`), теги (`git rev-parse`), префиксы SHA
(`git rev-parse --disambiguate`), короткие SHA (`rev-parse --short`) и обход
истории (`git rev-list`, `rev-list --no-merges`).

Партия 7 (модуль 10, финальная по ядру): `src/capi.S` — все 21 обёртка
`*_s` из `src/capi.asm` основного проекта (структуры запроса/результата,
коды возврата и порядок полей — те же, ABI — AAPCS64), плюс сборка самого
драйвера `minigit/minigit.c` под aarch64 **без правок драйвера**
(`make driver`, статически, запуск под `qemu-aarch64`), интеграционный стенд
`scripts/integration.sh` (драйвер против настоящего git: чтение, полный цикл
записи в `.git`, `fast-import`, `remote/bundle/fetch/push/gc` — 100 сверок,
`git fsck --strict` чист) и сборка под Android через NDK
(`scripts/android-build.sh`) с прогоном на телефоне (HRY-LX1, Android 10:
17 сверок, вывод и коды как у git).

Отчёты по партиям: `build/port-batch3-progress.md` (модули 6 и 7а),
`build/port-batch4-progress.md` (модуль 7б: deflate и inflate),
`build/port-batch5-progress.md` (модули 8 и 9а: pack, objmodel, refs, idxhash),
`build/port-batch6-progress.md` (модуль 9б: packread, odb, odbio, history),
`build/port-batch7-progress.md` (модуль 10: capi, драйвер, стенд, Android).

## Быстрый старт

    scripts/bootstrap.sh          # качает qemu-user и binutils-aarch64 (без root)
    scripts/bootstrap-driver.sh   # + кросс-gcc и libc для сборки драйвера
    make test                     # векторы + сборка + прогон 18 харнессов под qemu
    make check-tables             # таблицы/константы против x86-64 ядра (побайтово)
    make diff-x86                 # x86-64 и AArch64 ядра на одних входах, байт в байт
    make check-frames             # баланс кадра стека в src/*.S
    make test-capi                # C-тест всех 21 обёрток capi (188 случаев)
    make driver                   # minigit под aarch64 (без правок драйвера)
    make integration              # стенд: драйвер против настоящего git (под qemu)
    make android                  # minigit для Android через NDK
    make android-test             # + прогон на подключённом телефоне (adb)
    make batch7                   # всё перечисленное подряд
    make                          # test + check-tables + diff-x86
    make bootstrap-sysroot        # + sysroot с НАСТОЯЩИМ arm64-git (без root)
    make bench-aarch64            # бенчмарк: наш против arm64-git, один qemu
    make bench-aarch64-phone      # те же операции на подключённом телефоне

План порта и порядок модулей — `docs/PORTING.md`.

## Бенчмарк на AArch64 против настоящего git

`scripts/bootstrap-sysroot-arm64.sh` собирает sysroot из пакетов
ports.ubuntu.com (`apt-get` с собственными `Dir::State`/`sourcelist`, без root):
там git 2.53.0 для arm64 и его библиотеки. `scripts/bench-aarch64.sh` гоняет
наш `build/minigit_a64` и этот git ОДНИМ qemu-aarch64 на одних фикстурах
(упакованный клон, свободные объекты, крупный синтетический с дельтами и
репозиторий, записанный нашим же мини-гитом), медианой из 5, и пишет
`build/bench_aarch64.json` + таблицу. Отчёт с числами, оговорками и колонкой
абсолютных времён с телефона — `build/bench-aarch64-report.md`.
qemu замедляет обе стороны, поэтому сравнимы отношения, а не миллисекунды.