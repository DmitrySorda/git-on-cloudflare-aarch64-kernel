# Порт ядра мини-гита на AArch64 — план

## 1. Что и зачем

Ядро (NASM x86-64, 5595 инструкций, 123 функции) обслуживает C-драйвер через
обёртки `capi.asm`. Драйвер — переносимый C (System V ABI на обеих
архитектурах), поэтому порт ядра = перенос каждой функции с её контрактом.
Цель — запуск на AArch64 (Linux/Android/iOS), затем остальные ОС.

## 2. Окружение и проверка

- Сборка: GNU as/ld для aarch64 (`scripts/bootstrap.sh` тянет binutils без root:
  `apt-get download` + `dpkg-deb -x`), фолбэк — clang с `--target=aarch64-linux-gnu`.
- Запуск: `qemu-aarch64` (user-mode) из пакета `qemu-user`, тоже без root.
- Тесты: харнесс без libc (syscalls write/exit), векторы — `tools/vectors.py`
  (zlib/hashlib/binascii), плюс сверка с выводами x86-64 ядра на тех же векторах.

## 3. Порядок модулей (снизу вверх, каждый — отдельный срез)

| № | модуль | контракт | приёмка |
|---|--------|----------|---------|
| 1 | crc32 | update(crc,ptr,start,end)->crc; finish(crc)->~crc | zlib.crc32, 18 векторов |
| 2 | adler32 | update(adler,ptr,start,end)->adler | zlib.adler32 |
| 3 | sha1 | one_shot/update/finish по контракту x86-64 | hashlib.sha1 |
| 4 | sha256 | то же | hashlib.sha256 |
| 5 | b64 | encode/decode | base64 |
| 6 | ofsdelta/delta | расстояние, varint, применение | эталоны git + x86-64 |
| 7 | huff/deflate/inflate | zlib-поток | zlib + x86-64, фаззинг |
| 8 | pack/objmodel | разбор заголовков, SHA объектов | git + x86-64 |
| 9 | refs/odb/odbio/history/idxhash | ссылки, база объектов, индексы | git + x86-64 |
| 10 | packread/deltaapply/capi | .idx v2, цепочки дельт, обёртки для C | стенд против git |

## 4. Критерии готовности модуля

1. Символы и контракт совпадают с x86-64 ядром (те же имена, те же аргументы).
2. Векторы границ (0/1/55/56/63/64/65/119/120, блоки, длинные случайные)
   дают те же результаты, что zlib/hashlib и x86-64 ядро.
3. Прогон под qemu — код 0, харнесс печатает сводку.
4. Без libc; little-endian (AArch64 LE), big-endian не цель.
5. В файле модуля — какие регистры использует, трогает ли стек, какие флаги.
6. Таблицы и константы модуля совпадают с x86-64 ядром побайтово
   (`make check-tables`), а результаты на общих входах — совпадают с
   результатами x86-64 ядра (`make diff-x86`).

## 5. Общий критерий готовности

- Драйвер основного проекта собирается под aarch64 и линкуется с новым ядром
  без правок драйвера.
- Стенд «мини-гит против git» проходит на AArch64 под qemu (5527 сверок или
  честный эквивалент).
- Точечные команды не хуже 1,0x от git на aarch64.

## 6. Уже сделано

- 2026-12-13: репозиторий создан, окружение проверено (as/ld/qemu).
- Модуль 1 (crc32) перенесён и проверен (16 случаев).
- Модули 2–5 перенесены и проверены под qemu: adler32 (43 случая),
  sha1 (33), sha256 (33), b64 (93 — декодирование, кодирование и круговой
  рейс). `make test` прогоняет все харнессы подряд и печатает
  «<модуль>: PASS, случаев: N».
- Появились ещё две проверки (`make` запускает их вместе с `make test`):
  * `make check-tables` — дифференциальная сверка таблиц и констант с x86-64
    ядром: crc32_table, sha256 K и H0 разбираются из `../src/*.asm` и
    сравниваются побайтово с .rodata собранных AArch64-объектов; таблицы b64
    строятся по правилам `../src/b64.asm` и тоже сверяются;
  * `make diff-x86` — оба ядра (x86-64 из основного проекта через nasm и
    AArch64 из этого репозитория) считают один и тот же набор случаев и пишут
    сырой поток результатов; потоки сравниваются байт в байт (372 байта:
    adler32/цепочка, crc32, sha1, sha256, b64). Опора на python-эталоны при
    этом остаётся основной: она не требует, чтобы рядом лежал основной проект.
- Партия 3 (2026-12-13): модуль 6 перенесён целиком — `ofs_delta_distance`
  (23 случая), все примитивы дельты, `delta_create` (жадный поиск с индексом
  окон и кэшем последней базы) и `delta_apply`/`delta_varint_at` (155 случаев
  в одном харнессе); модуль 7а — таблицы Хаффмана `huff_lengths`,
  `huff_pick_min`, `huff_codes` (48 случаев). Дифференциал вырос до 141 651
  байта и по-прежнему совпадает байт в байт; `check-tables` дополнительно
  сверяет `cl_order`, размеры алфавитов Хаффмана и константы `DELTA_*`.
  Подробный отчёт — `build/port-batch3-progress.md`. Тогда осталось не
  перенесено: `count_tokens`, `build_clc`, `emit_block`, `emit_dynamic`,
  `deflate_dyn`/`deflate_multi` (это 7б — им нужны `len_base`/`dist_base` и
  `put_bits` из `deflate.asm`); закрыто партией 4.
- Партия 4 (2026-12-13): модуль 7 целиком. `src/deflate.S` — сжатие: битовый
  вывод (`put_bits`/`put_huff`/`put_literal`/`put_match`), цепочки LZ77
  (`hash_at`/`chain_insert`/`chain_find`/`chain_reset`), токенизация с
  отложенным совпадением (`lz_tokenize`/`lz_token_body`), частоты
  (`count_tokens`), таблица кодов длин (`build_clc`), стоимости
  (`cost_fixed`/`cost_dynamic`), вывод блоков (`emit_block`/`emit_dynamic`) и
  `deflate_fixed`/`deflate_dyn`/`deflate_dyn_lim`/`deflate_multi`.
  `src/inflate.S` — разжатие: BTYPE 00/01/10, обрезка, NLEN, канонические коды
  Хаффмана и быстрые таблицы на 9 бит, копирование совпадений, Adler-32, коды
  `inf_err` 1..9 и предел раскрытия `inflate_lim`. Харнессы: deflate 264
  проверки (132 прогона: фиксированный, динамический, предел 4096 и предел 100,
  каждый ещё и обратным разбором своим `inflate`), inflate 615 проверок
  (470 потоков: zlib всех уровней и стратегий, смешанные блоки, обрезка на
  каждом байте первых 64 байт, битые потоки вручную, 332 фаззинг-случая).
  Дифференциал вырос до 2 023 047 байт и совпадает байт в байт — включая
  частичный вывод при отказах, коды ошибок и адрес первого байта за
  zlib-потоком; `check-tables` дополнительно сверяет 237 байт таблиц
  `len_base`/`len_extra`/`dist_base`/`dist_extra`, 8 констант сжатия и
  `inf_cl_order` с x86-64 ядром. Подробный отчёт —
  `build/port-batch4-progress.md`.

- Партия 5 (2026-12-13): модули 8 и 9а. `src/pack.S` — заголовок пака,
  varint-заголовок записи, запись объекта и OFS-дельты, трейлер SHA-1
  (`pack_header`/`pack_obj_header`/`pack_entry`/`pack_entry_delta`/
  `pack_trailer`); `src/objmodel.S` — разбор и сборка заголовков объектов,
  hex <-> двоичный SHA, поля коммита (`obj_parse_header`, `obj_header_encode`,
  `sha_hex_to_bin`, `sha_bin_to_hex`, `commit_next_sha`, `commit_tree_sha`);
  `src/refs.S` — правила имён `check_refname_format`, свободный файл ссылки,
  последний компонент имени, перечисление и двоичный поиск в packed-refs,
  строка objects.idx; `src/idxhash.S` — хеш-таблица строк индекса, поиск по
  ней и чтение тела через callback. Харнессы: pack 71 случай, objmodel 113,
  refs 152, idxhash 80 (всего 416 новых). Эталоны — python-модели с проверкой
  настоящим git: `git index-pack`/`git verify-pack` принимают собранные нами
  паки (и недельтовые, и OFS-дельту — SHA итогового объекта сверен),
  `git check-ref-format` подтверждает все 49 случаев правил имён,
  `git for-each-ref` сверяет перечисление настоящего packed-refs (вместе с
  peeled-строкой аннотированного тега), `git cat-file` — разбор коммитов
  (дерево и родители, включая слияние с двумя родителями). `make test` —
  14 модулей PASS; `check-tables` дополнительно сверяет 768 байт таблиц
  `ref_disp`/`ref_hex`/`ref_space`, 37 байт `.rodata` объектной модели и
  5 констант формата пака с x86-64 ядром (и по тексту источников, и побайтово
  с собранным объектом); дифференциал вырос до **2 038 254 байт** и совпал
  байт в байт. Подробный отчёт — `build/port-batch5-progress.md`.

- Партия 6 (2026-12-13): модуль 9б целиком — `packread`, `odb`, `odbio`,
  `history`. `src/packread.S` — заголовок пака, заголовки записей,
  расстояние OFS_DELTA, SHA базы REF_DELTA и разжатие тела записи
  (`pack_read_header`, `pack_next_header`, `pack_read_ofs`,
  `pack_read_ref_delta`, `pack_inflate_entry`); `src/odb.S` — деревья,
  annotated tag и поиск по индексам (12 функций, включая префиксные поиски
  и разыменование цепочки тегов); `src/odbio.S` — хранилище объектов со
  своим поточным SHA-1; `src/history.S` — поля коммита, пояс, календарь
  (Hinnant), таблица «уже видели» и очередь по дате (обход в порядке
  `git rev-list`). Харнессы: packread 178, odb 349, odbio 131, history 456
  случаев (всего 1 114 новых проверок). Эталоны — настоящий git:
  `repack` + `verify-pack -v` (разбор настоящего пака и дельт), `ls-tree`,
  `rev-parse <tag>^{}`, `rev-parse --disambiguate`, `rev-parse --short`,
  `cat-file`, `hash-object`, `rev-list` и `rev-list --no-merges`.
  `make test` — 18 модулей PASS; `check-tables` дополнительно сверяет
  константы `packread`, таблицу `odb_hex_tab` + ключевые слова тега +
  раскладку `.idx` и имена дат `history`; дифференциал вырос до
  **2 072 704 байт** (+34 450) и совпал байт в байт фазами packread (5),
  odb (11 — без `odb_resolve_deref`), odbio (4) и history (6). Подробный
  отчёт — `build/port-batch6-progress.md`.

- Партия 7 (2026-12-13, финальная по ядру): модуль 10 — C-API и сам
  драйвер. `src/capi.S` переносит все 21 обёртку `*_s` из `src/capi.asm`
  основного проекта: запрос — указатель в x0 (на x86-64 это RDI), результат
  обёртки — x0, поля структуры результата заполняются из возвратов ядра по
  порядку x0, x1, x2, x3, x4 (в x86-64 это RAX, RDX, RCX, R8, R9). Коды
  возврата, нулевые проверки запроса и порядок полей — дословно как в
  `capi.asm` (контракты срезов 9, 11, 21, 23a, 24a, 25а). Драйвер
  `minigit/minigit.c` + `minigit/kernel.h` основного проекта собирается под
  aarch64-linux-gnu **без единой правки** (`make driver`,
  `scripts/bootstrap-driver.sh` ставит кросс-gcc и libc теми же .deb без root);
  ABI сошёлся, потому что запрос у всех обёрток — указатель, а callback'и
  (`odb_read_callback` и др.) на обеих архитектурах идут аргументами в
  первых регистрах.

  Проверки партии: `make test-capi` — C-тест `tests/capi.c` на все 21 обёртку
  (188 случаев: коды, поля результатов, курсоры «вход и выход», битые
  запросы, разжатие/заголовок объекта, паки, `.idx` v2, varint дельты);
  `make integration` — стенд `scripts/integration.sh` «драйвер против
  настоящего git» на временных репозиториях, **100 сверок**: rev-parse во все
  формы (HEAD, `^{tree}`, `~N`, `^N`, `<rev>:<path>`, сокращённый SHA,
  `--verify`, `-q`), cat-file `-t/-s/-p/-e/--batch-check`, for-each-ref
  (`--format`, `--sort`, `--points-at`), rev-list (`--count`, `--parents`,
  `-n`, `--no-merges`), log `--format`, merge-base `--is-ancestor`,
  show `--format`, ls-tree (`-l`, подкаталог), count-objects,
  check-ref-format, fsck; полный цикл записи в настоящий `.git`
  (hash-object -w, mktree, commit-tree, update-ref с `--stdin` и `-d`,
  pack-refs `--all` — `packed-refs` и файлы ссылок побайтно как у git),
  fast-import (те же ссылки и объекты), remote/bundle/fetch/push по
  локальному пути и gc; после записи настоящий `git fsck --strict` чист.
  `make android`/`make android-test` — сборка NDK 27.3 и прогон на телефоне.

  Найден и исправлен ЛАТЕНТНЫЙ БАГ ПАРТИИ 5, который не видели ни харнессы,
  ни дифференциал: в `ref_short_name` (`src/refs.S`) кадр выделялся на 32
  байта, а снимался на 16 — SP у вызывающего уезжал на 16 байт за вызов.
  На ассемблерном харнессе значения результата совпадали, а C-драйвер ловил
  «stack smashing detected»/segfault. Для этого класса ошибок добавлен
  статический чекер `tools/check_frames.py` (`make check-frames`): считает
  выделение/освобождение кадра по каждому символу и обращения к [sp, #K] за
  своим кадром; функции с общим хвостом (`inflate_lim` -> `inflate_body`)
  пропускает. Сейчас: 160 функций, находок нет.

## 7. Прогон на реальном Android-устройстве (2026-12-13)

Устройство: **HRY-LX1 (Huawei P10 Lite), Android 10, ABI arm64-v8a**, `uname -m` = aarch64.

    ADB=~/Android/Sdk/platform-tools/adb scripts/device-test.sh

Скрипт: `adb devices` → инфо устройства → push всех `harness_*` в
`/data/local/tmp/minigit-aarch64` → `chmod 755` → запуск → PASS/FAIL по коду
возврата. После партии 7 идут все 18 модулей: **18/18 PASS** — crc32 16,
adler32 43, sha1 33, sha256 33, b64 93, ofsdelta 23, delta 155, huff 48,
deflate 264, inflate 615, pack 71, objmodel 113, refs 152, idxhash 80,
packread 178, odb 349, odbio 131, history 456 случаев.

Харнессы статические, без libc: bionic не задействован, ядро чистое — это и
есть проверка «настоящего» AArch64 без qemu-эмуляции.

Сам драйвер на телефоне проверяет `scripts/android-build.sh --device`:
NDK 27.3 (`aarch64-linux-android21-clang`) собирает `build/minigit_android`
(PIE; статическая сборка на этом ядре не запускается — bionic требует
выравнивания TLS-сегмента 64 байта), бинарь кладётся в
`/data/local/tmp/minigit-aarch64`, и на нём исполняются init, hash-object -w,
cat-file -t/-s/-p, for-each-ref, rev-parse, rev-list, log, fsck на репозитории,
собранном git на хосте (вывод и коды сверяются с git), а репозиторий,
записанный мини-гитом НА ТЕЛЕФОНЕ, забирается обратно и настоящий
`git fsck --strict` по нему чист. Итог: **17/17 сверок PASS**.

Запасной путь без отладки по USB: `build/device-pack.tgz` (10 статических
харнессов + README) — скопировать на телефон и запустить в Termux.

## 8. Настоящий git 2.53.0 на Android: сборка и стенд (срез 51, 2026-12-15)

До среза 51 на телефоне настоящего git не было: `scripts/android-build.sh --device`
сверял вывод `minigit_android` с выводом git, посчитанным НА ХОСТЕ (x86-64).
Теперь git 2.53.0 собран под Android (aarch64, NDK 27.3, bionic, API 21),
лежит в `/data/local/tmp/minigit-aarch64/git/bin/git` и отвечает
`git version 2.53.0`, а `scripts/git-device-stand.sh` гоняет НАШ драйвер и
НАСТОЯЩИЙ git на одном и том же телефоне. Решение владельца (2026-12-15):
телефон — стенд КОРРЕКТНОСТИ; замеры производительности — только на x86-64
против настоящего git (в под qemu — только сборка/функциональные прогоны).

### 8.1. Сборка: `scripts/build-git-android.sh`

Скрипт воспроизводимый: скачивает (если нет) `git-2.53.0.tar.gz` (c kernel.org)
и `zlib-1.3.1.tar.gz` (c github), печатает их sha256, собирает статическую
`libz.a` NDK-шным clang-ом и git. Запуск — тяжёлый, поэтому через memguard:

    ../tools/memguard.sh run git-android-build 1200 -- \
        bash scripts/build-git-android.sh

Ключи: `--clean` (снести `build/git-android` и собрать заново), `JOBS` (по
умолчанию 2, больше двух не берётся — сборка тяжёлая). Всё кладётся в
`build/git-android/`: `git` (бинарь, 4 204 920 байт), `templates` (шаблоны
для `git init`), `src/` (исходники и объекты), `zlib/`, `make.log`,
`build.log`, `include/android-compat.h` (подпорка, см. 8.2).

Итог сборки (ELF):

    ELF 64-bit LSB pie executable, ARM aarch64, version 1 (SYSV),
    dynamically linked, interpreter /system/bin/linker64, for Android 21,
    built by NDK r27d (13750724), not stripped

PIE обязателен (targetSdk 21 не исполняет не-PIE). Динамически, а не `-static`:
bionic требует выравнивания TLS-сегмента 64 байта — та же причина, что у
драйвера (`scripts/android-build.sh`). Никаких установок приложений и root:
только файлы в `/data/local/tmp`.

### 8.2. Конфигурация git на Android и что из этого вышло

`build/git-android/src/git-2.53.0/config.mak` пишет сам скрипт. Флаги
«без сети/шифрования/переводов»: `NO_OPENSSL`, `NO_CURL`, `NO_EXPAT`,
`NO_GETTEXT`, `NO_TCLTK`, `NO_PERL`, `NO_PYTHON`, `NO_ICONV`,
`NO_INSTALL_HARDLINKS`; плюс `SHELL_PATH = /system/bin/sh` (на Android нет
`/bin/sh`), `prefix = /data/local/tmp/git`, `ZLIB_PATH` на собранную libz.a.

Всё, что упирается в bionic, выясняется ПРОБНОЙ СБОРКОЙ до `make` (результат
печатается в лог и попадает в `config.mak`):

| проба | bionic API 21 | что пишется в config.mak |
| --- | --- | --- |
| `strlcpy` | есть | `NO_STRLCPY =` (пусто — берём системный) |
| `strcasestr` | есть | `NO_STRCASESTR =` (пусто) |
| `sysinfo` + `<sys/sysinfo.h>` | есть | `HAVE_SYSINFO = YesPlease` |
| `sync_file_range` | НЕТ | `HAVE_SYNC_FILE_RANGE =` (пусто — не звать) |
| `REG_STARTEND` в `<regex.h>` | есть | `NO_REGEX =` (пусто — системный regex, не `compat/regex`) |
| `getrandom` (`<sys/random.h>`) | НЕТ (объявлен только с API 28) | `CSPRNG_METHOD =` (пусто → git берёт свой запасной путь, `/dev/urandom` в `wrapper.c`) |
| `pthread_create` | в libc | `PTHREAD_LIBS =` (пусто; `-lpthread` в NDK нет — `ld.lld: unable to find library -lpthread`) |
| `pthread_setcancelstate` | НЕТ (нет и в libc.so: `llvm-nm` по stub-библиотеке — ни одного символа отмены потоков) | заголовок-подпорка, см. ниже |

**Подпорка вместо правки исходников.** git 2.53 зовёт `pthread_setcancelstate`
ровно в одном месте — `run-command.c` (`atfork_prepare`/`atfork_parent`;
проверено `grep` по всем `*.c`), а в bionic отмены потоков нет вовсе.
Вместо патча `run-command.c` скрипт генерирует
`build/git-android/include/android-compat.h` с `PTHREAD_CANCEL_DISABLE/ENABLE`
и пустой `static inline int pthread_setcancelstate(int, int *)`; заголовок
подключается сборке через `-include` в `CFLAGS` (только если проба показала
отсутствие функции). Исходники git не тронуты — `git-2.53.0` распакован из
тары как есть, ни одного изменённого байта.

**Два прохода сборки.** `SHELL_PATH` нужен разный на хосте и на устройстве:
Makefile git запускает генераторы (`generate-cmdlist.sh`, `generate-configlist.sh`,
`generate-hooklist.sh`, `GIT-VERSION-GEN`) как `$(SHELL_PATH) ./…`, а на хосте
`/system/bin/sh` нет. Поэтому:

1. проход 1 — `make SHELL=/bin/sh SHELL_PATH=/bin/sh` (`SHELL` — шелл самих
   рецептов make: Makefile пишет `SHELL = $(SHELL_PATH)`, поэтому задаётся в
   командной строке) — собирается всё;
2. проход 2 — `make SHELL=/bin/sh SHELL_PATH=/system/bin/sh
   "version_gen=…/bin/sh …"`; макрос `version_gen` из `shared.mak`
   переопределён в командной строке, чтобы версия по-прежнему генерировалась
   хост-шеллом, а в объекты (`-DSHELL_PATH`) ушёл путь Android: там ровно
   четыре объекта — `run-command.o`, `help.o`, `builtin/help.o`,
   `builtin/var.o` (`git_shell_path`, фолбэк exec при ENOEXEC, `execl` в
   `git help`, `GIT_SHELL_PATH`), они заранее сносятся.

### 8.3. Что работает на телефоне, а что нет

Проверено на устройстве (HRY-LX1, Android 10, arm64-v8a; лог
`build/minigit-51-git-func.log`): `--version`, `init`, `add`, `commit`,
`hash-object -w`, `mktree`, `commit-tree`, `update-ref`, `pack-refs`, `log`,
`rev-list`, `rev-parse`, `ls-tree`, `merge-base`, `merge`, `tag` (лёгкие и
аннотированные), `cat-file -t/-s/-p/--batch-check/--batch`, `for-each-ref`,
`count-objects`, `fsck --strict`, `gc`, `repack -adf`, `pack-objects`,
`index-pack`, `verify-pack`, `bundle create/verify/list-heads`, `clone`,
`fetch`, `push` по ЛОКАЛЬНОМУ пути. Каждая команда — по коду 0, объекты
сходятся с git на хосте байт в байт (см. 8.4).

Что НЕ работает и почему:

* **Сеть**: `NO_CURL` и `NO_OPENSSL` — `http(s)://` и `ssh://` транспорта нет
  (`git clone https://…` откажет). Локальный путь, `file://`, `git://` через
  `git-daemon` не собирались; для стенда сеть и не нужна.
* **Шебанг-подкоманды**: с `NO_PERL`/`NO_PYTHON`/`NO_TCLTK` скриптовые
  подкоманды (`git submodule`, `git filter-branch`, `git mergetool`,
  `git instaweb`, `gitk`, `git gui`) не ставятся и не работают; на устройство
  кладётся только сам бинарь. Встроенные (builtin) команды — работают все.
* **Поштучные builtins**: локальный транспорт зовёт `git-receive-pack` и
  `git-upload-pack` как ОТДЕЛЬНЫЕ программы, поэтому в каталоге с бинарём нужны
  симлинки на него же (`git-receive-pack`, `git-upload-pack`,
  `git-upload-archive`) — без них `git push` по локальному пути падает
  «`git-receive-pack: inaccessible or not found`». Стенд их ставит сам.
* **Переводы**: `NO_GETTEXT` — сообщения только английские (как и у нас).
* **`git gc` пишет лишнее**: `info/refs` и `objects/info/commit-graph` (его
  ускорители); наш `gc` их не пишет. В стенде список файлов `.git` из-за
  этого сравнивается без этих двух путей (названо в 8.4).
* `git --exec-path` = `/data/local/tmp/git/libexec/git-core` (каталог не
  создаётся): встроенным командам он не нужен (разбираются в самом процессе),
  а поштучным — нужны симлинки из PATH (см. выше).

### 8.4. Стенд на устройстве: `scripts/git-device-stand.sh`

    ADB=~/Android/Sdk/platform-tools/adb SERIAL=… \
        ../tools/memguard.sh run git-device-stand 1800 -- \
        bash scripts/git-device-stand.sh

Скрипт: ставит на устройство git, шаблоны, симлинки и `build/minigit_android`;
забирает версию (`git version 2.53.0`); запускает НА УСТРОЙСТВЕ сценарий,
который НАСТОЯЩИМ git собирает две фикстуры (рыхлую и упакованную — `git gc`),
прогоняет пары команд и складывает результаты в `out/`; забирает `out/` на
хост и сравнивает там (на устройстве `diff`/`cmp` не нужны). Нормализуются
пути устройства (`<REPO>`, `<WORK>`, `<REMOTE>`) и имена паков
(`pack-<40 hex>` → `pack-X`).

Что сверяется в каждой паре (одинаковые аргументы, одинаковое окружение
`HOME/GIT_CONFIG_GLOBAL/GIT_TEMPLATE_DIR/TMPDIR/GIT_CONFIG_NOSYSTEM=1`, фиксированные
даты — иначе `commit-tree` берёт текущую секунду и SHA расходятся):

* код выхода, stdout и stderr — байт в байт;
* состояние репозитория, посчитанное НАСТОЯЩИМ git в обоих:
  `for-each-ref --format='%(refname) %(objectname) %(objecttype)'`,
  `fsck --strict`, список файлов `.git` (с точностью до имени пака; без
  `info/refs` и `objects/info/commit-graph`, которые пишет только `git gc`).

Группы сверок (всего **85**, лог `build/minigit-51-stand.log`,
подробности `build/git-device-stand/out/`):

* **(а) наш читает git-ово, рыхлая фикстура** (40 пар): `rev-parse` (HEAD,
  --verify, main, refs/heads/main, `HEAD^{tree}`, --short, отсутствующая),
  `cat-file` (-t, -s, -p HEAD, -p blob, -p подкаталог, -p дерево, -p тег,
  -t тег, -t исполняемый файл, отсутствующий путь, `--batch-check`, `--batch`),
  `for-each-ref` (три формы), `rev-list` (ход, --count, side), `log` (%H,
  "%H %s", side, отсутствующая ссылка), `merge-base` (main side, main main),
  `ls-tree HEAD`, `count-objects -v`, `fsck`/`fsck --strict`, `check-ref-format`
  (годная и дурная), `remote -v`, `remote add`, `remote add && remote -v`;
* **(б) наш читает упакованное git-ово** (10 пар, фикстура после `git gc`):
  `cat-file -t`, `-p blob`, `-p HEAD`, `rev-list --count`, `log`,
  `for-each-ref`, `fsck --strict`, `count-objects -v`, `rev-parse HEAD`,
  `merge-base`;
* **(в) запись** (14 пар): `hash-object -w --stdin`, `mktree`, `commit-tree`,
  `update-ref` (ставить и `-d`), `pack-refs --all`, `gc`/`gc -q`,
  `bundle create` (-`q` и без), `bundle verify`, `bundle list-heads`,
  `init -q`, `init -q -b trunk`;
* **(г) локальный транспорт** (6 пар): `push -q`, `push`, `push` тега,
  `push` двух ссылок, `fetch` в `refs/remotes/origin/main`, `fetch` в новую
  ветку; после каждой — ещё и состояние bare-приёмника (`for-each-ref`,
  `fsck --strict`);
* **(д) «git читает наше»** (8 близнецов): одинаковый репозиторий строится
  НАСТОЯЩИМ git и нашим мини-гитом одними командами (`init`, `hash-object -w`,
  `mktree`, `commit-tree` ×2, `update-ref` ×3, `pack-refs --all`), потом
  НАСТОЯЩИЙ git читает оба (`for-each-ref`, `fsck --strict`, `log`,
  `rev-list --count`, `cat-file -p HEAD`, `cat-file -p main:a.txt`,
  `ls-tree HEAD`, `count-objects -v`), и сверяется ещё и наш вывод по обоим;
* **(е) bundle крест-накрест** (2 сверки): `git bundle verify` и
  `git bundle list-heads` на бандле git и на бандле мини-гита, плюс наш
  `bundle verify/list-heads` на бандле git;
* **(ж) прочее** (5): `git --version` = `git version 2.53.0`; и четыре сверки
  «git на устройстве против git на хосте» — тот же детерминированный рецепт
  фикстуры собран git-ом 2.53.0 на x86-64, совпали `rev-parse HEAD`,
  `for-each-ref`, `log --format='%H %s'` и `rev-list --count --all`.

Итог: **PASS, 85 сверок** (70 пар git против нашего, 8 близнецов, 2 по bundle,
5 прочих). Прогонов подряд — два, оба PASS.

### 8.5. Расхождения, которые стенд нашёл (мини-гит в этом срезе не правился)

1. **`push` с коротким именем приёмника** (`git push <путь> main:main`):
   git печатает `* [new branch] main -> main` и создаёт ссылку приёмника, наш
   мини-гит печатает `* [new reference] main -> main` и ссылку НЕ создаёт
   (объекты уезжают, `fsck` приёмника видит “dangling commit”). С полными
   именами (`refs/heads/main:refs/heads/main`) совпадает всё, побайтно.
   В стенде 35 основного проекта формы с коротким именем приёмника нет — вот
   и вылезло. Кандидат в долг (не E-4).
2. **`fetch` в ветку, которая ВЫПИСАНА** (`refs/heads/main` при выписанном
   main): git отказывает кодом 128 («refusing to fetch into branch … checked
   out»), наш — исполняет. Тоже не входило в стенды 35/34.
3. `git gc` пишет `info/refs` и `objects/info/commit-graph`, наш `gc` — нет
   (ускорители чтения, на корректность не влияют).

### 8.6. Что где лежит и как запустить всё вместе

    ADB=~/Android/Sdk/platform-tools/adb SERIAL=H8HNW19C10001421 \
      bash ../tools/memguard.sh run git-android-build 1200 -- \
        bash scripts/build-git-android.sh          # git 2.53.0 под Android
    NDK=~/Android/Sdk/ndk/27.3.13750724 ADB=… SERIAL=… \
      bash ../tools/memguard.sh run android-build 900 -- \
        bash scripts/android-build.sh --device     # наш драйвер (17 сверок)
    ADB=… SERIAL=… bash ../tools/memguard.sh run device-test 900 -- \
        bash scripts/device-test.sh                # 18 харнессов
    ADB=… SERIAL=… bash ../tools/memguard.sh run git-device-stand 1800 -- \
        bash scripts/git-device-stand.sh           # 85 сверок против git

Внимание: `android-build.sh --device` делает `rm -rf /data/local/tmp/minigit-aarch64`
— сносит и установленный там настоящий git; `git-device-stand.sh` ставит его
заново, поэтому запускать стенд надо ПОСЛЕ `android-build.sh`.

Логи срезa 51: `build/minigit-51-git-build.log` (сборка), `build/minigit-51-git-func.log`
(функциональный прогон git на устройстве), `build/minigit-51-stand.log` (стенд),
`build/minigit-51-android-build.log`, `build/minigit-51-device-test.log`,
`build/minigit-51-analyze.log`, отчёт — `build/minigit-51-progress.md`.
