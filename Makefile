# Сборка и прогон AArch64-ядра мини-гита.
# Модули: crc32, adler32, sha1, sha256, b64 (партия 2); ofsdelta, delta
# (модуль 6) и huff (модуль 7а) — партия 3. Всё — GNU as/ld для aarch64,
# запуск под qemu-aarch64 (user-mode), без libc.

TC      := $(CURDIR)/build/toolchain/root/usr/bin
LIBDIR  := $(CURDIR)/build/toolchain/root/usr/lib/x86_64-linux-gnu:$(CURDIR)/build/toolchain/root/usr/lib
AS      := $(TC)/aarch64-linux-gnu-as
LD      := $(TC)/aarch64-linux-gnu-ld
OBJCOPY := $(TC)/aarch64-linux-gnu-objcopy
NM      := $(TC)/aarch64-linux-gnu-nm
QEMU    := $(TC)/qemu-aarch64
# Кросс-компилятор C для сборки самого драйвера (партия 7). Появляется из
# scripts/bootstrap-driver.sh (gcc-15-aarch64-linux-gnu + libc6-dev-arm64-cross
# из тех же .deb, что и binutils); имя с версией, симлинк без версии.
CC_A64  := $(TC)/aarch64-linux-gnu-gcc
# Те же флаги, что у x86-64 сборки драйвера в основном проекте (Makefile:
# CFLAGS = -O2 -fno-stack-protector -fno-pie -no-pie -Wall -Wextra), плюс
# -static: под qemu-aarch64 (user-mode) не нужен sysroot и ld.so хоста.
CFLAGS_A64 ?= -O2 -fno-stack-protector -fno-pie -no-pie -Wall -Wextra -static
# Драйвер основного проекта читаем оттуда же, откуда векторы (X86DIR).
MINIGITDIR ?= $(X86DIR)/minigit
NASM    ?= nasm
X86LD   ?= ld
PYTHON  ?= python3
BUILD   := build

# Основной проект (x86-64 ядро) — только читаем: сверка таблиц и дифференциальный
# прогон на одних и тех же входах. Переопределяется: make X86DIR=/путь
X86DIR  ?= $(CURDIR)/..

export LD_LIBRARY_PATH := $(LIBDIR)

MODULES     := crc32 adler32 sha1 sha256 b64 ofsdelta delta huff deflate inflate \
               pack objmodel refs idxhash packread odb odbio history
# У crc32 свой набор векторов (build/vectors.inc, tools/vectors.py), у
# остальных — build/vectors_<модуль>.inc из tools/vectors_<модуль>.py.
VECSRC      := $(filter-out crc32,$(MODULES))
VECINC      := $(BUILD)/vectors.inc $(addprefix $(BUILD)/vectors_,$(VECSRC:=.inc))
# nasm-варианты тех же данных для драйвера x86-64 (пишутся теми же генераторами)
VENASM      := $(BUILD)/vectors_ofsdelta_nasm.inc $(BUILD)/vectors_delta_nasm.inc \
               $(BUILD)/vectors_huff_nasm.inc $(BUILD)/vectors_deflate_nasm.inc \
               $(BUILD)/vectors_inflate_nasm.inc $(BUILD)/vectors_pack_nasm.inc \
               $(BUILD)/vectors_objmodel_nasm.inc $(BUILD)/vectors_refs_nasm.inc \
               $(BUILD)/vectors_idxhash_nasm.inc $(BUILD)/vectors_packread_nasm.inc \
               $(BUILD)/vectors_odb_nasm.inc $(BUILD)/vectors_odbio_nasm.inc
HARNESS     := $(addprefix $(BUILD)/harness_,$(MODULES))
MODULE_OBJS := $(addprefix $(BUILD)/,$(MODULES:=.o))
HARNESS_OBJS:= $(addsuffix .o,$(HARNESS))
# x86-64 объекты ядра для дифференциала и сверки таблиц
X86MODULES  := adler32 sha1 sha256 b64 crc32 ofsdelta delta deltaapply huff \
               deflate inflate pack objmodel refs idxhash \
               packread odb odbio history

# Объекты модулей и .inc нужны целям check-tables/diff-x86: без .SECONDARY make
# сносит их как «промежуточные» файлы шаблонных правил в конце прогона.
.SECONDARY: $(MODULE_OBJS) $(HARNESS_OBJS) $(VECINC) $(VENASM) \
            $(BUILD)/a64diff $(BUILD)/a64diff.o

.PHONY: all test vectors check-tables diff-x86 bootstrap clean \
        driver test-capi check-frames integration android android-test batch7 \
        bootstrap-sysroot bench-aarch64 bench-aarch64-phone analyze

all: test check-tables diff-x86

bootstrap:
	scripts/bootstrap.sh

$(BUILD):
	mkdir -p $(BUILD)

vectors: $(VECINC)

$(BUILD)/vectors.inc: tools/vectors.py | $(BUILD)
	$(PYTHON) $< --out $@

# Каждый генератор пишет свой GNU as .inc в $@ и nasm-вариант того же набора
# данных в build/*_nasm.inc (пути по умолчанию внутри генератора).
$(BUILD)/vectors_%.inc: tools/vectors_%.py | $(BUILD)
	$(PYTHON) $< --out $@

$(BUILD)/%.o: src/%.S | $(BUILD)
	$(AS) -o $@ $<

$(BUILD)/harness_%.o: tests/harness_%.S $(BUILD)/vectors_%.inc tests/harness_util.inc | $(BUILD)
	$(AS) -o $@ $<

$(BUILD)/harness_crc32.o: tests/harness_crc32.S $(BUILD)/vectors.inc tests/harness_util.inc | $(BUILD)
	$(AS) -o $@ $<

$(BUILD)/harness_%: $(BUILD)/harness_%.o $(BUILD)/%.o
	$(LD) -o $@ $^ -e _start

# Сжатие и разжатие связаны друг с другом: deflate зовёт adler32 и таблицы
# Хаффмана из huff, а inflate — сами таблицы кодов длин/расстояний из deflate,
# а обратный разбор в харнессе сжатия идёт через модуль inflate.
$(BUILD)/harness_deflate: $(BUILD)/harness_deflate.o $(BUILD)/deflate.o \
                          $(BUILD)/huff.o $(BUILD)/adler32.o $(BUILD)/inflate.o
	$(LD) -o $@ $^ -e _start

$(BUILD)/harness_inflate: $(BUILD)/harness_inflate.o $(BUILD)/inflate.o \
                          $(BUILD)/deflate.o $(BUILD)/huff.o $(BUILD)/adler32.o
	$(LD) -o $@ $^ -e _start

# odb — деревья, теги и поиск по индексу: objmodel (hex и заголовки),
# refs (строка объектов.idx), idxhash (таблица гнёзд).
$(BUILD)/harness_odb: $(BUILD)/harness_odb.o $(BUILD)/odb.o $(BUILD)/objmodel.o \
                      $(BUILD)/refs.o $(BUILD)/idxhash.o
	$(LD) -o $@ $^ -e _start

# odbio — хранилище: свой поточный SHA-1 плюс odb (поиск по индексу)
# и objmodel (заголовок объекта, hex).
$(BUILD)/harness_odbio: $(BUILD)/harness_odbio.o $(BUILD)/odbio.o $(BUILD)/odb.o \
                        $(BUILD)/objmodel.o $(BUILD)/refs.o $(BUILD)/idxhash.o
	$(LD) -o $@ $^ -e _start

# history — обход истории: objmodel (поля коммита) плюс свои порядки
# очереди и таблица «уже видели» (2^8 записей по 24 байта).
$(BUILD)/harness_history.o: tests/harness_history.S $(BUILD)/vectors_history.inc tests/harness_util.inc | $(BUILD)
	$(AS) -I . -o $@ $<

$(BUILD)/harness_history: $(BUILD)/harness_history.o $(BUILD)/history.o $(BUILD)/objmodel.o
	$(LD) -o $@ $^ -e _start

# Разбор пака разжимает тела нашим inflate (сам он опирается на таблицы
# deflate и adler32).
$(BUILD)/harness_packread: $(BUILD)/harness_packread.o $(BUILD)/packread.o \
                           $(BUILD)/inflate.o $(BUILD)/deflate.o $(BUILD)/huff.o \
                           $(BUILD)/adler32.o
	$(LD) -o $@ $^ -e _start

# Запись пака сжимает тело нашим deflate и считает SHA-1 трейлера; слой ссылок
# зовёт sha_hex_to_bin из objmodel, а слой хеш-таблицы — разбор строки индекса
# из refs.
$(BUILD)/harness_pack: $(BUILD)/harness_pack.o $(BUILD)/pack.o $(BUILD)/deflate.o \
                       $(BUILD)/huff.o $(BUILD)/adler32.o $(BUILD)/ofsdelta.o \
                       $(BUILD)/sha1.o
	$(LD) -o $@ $^ -e _start

$(BUILD)/harness_refs: $(BUILD)/harness_refs.o $(BUILD)/refs.o $(BUILD)/objmodel.o
	$(LD) -o $@ $^ -e _start

$(BUILD)/harness_idxhash: $(BUILD)/harness_idxhash.o $(BUILD)/idxhash.o \
                          $(BUILD)/refs.o $(BUILD)/objmodel.o
	$(LD) -o $@ $^ -e _start

# Все харнессы подряд: каждый печатает «<модуль>: PASS, случаев: N» и должен
# завершиться кодом 0 (код возврата = число провалов).
test: $(HARNESS)
	@set -e; \
	for m in $(MODULES); do \
	  $(QEMU) $(BUILD)/harness_$$m || { echo "$$m: FAIL (код возврата $$?)"; exit 1; }; \
	done; \
	echo "make test: PASS — $(words $(MODULES)) модуля ($(MODULES))"

# Дифференциальная сверка таблиц и констант с x86-64 ядром основного проекта
# (только если он рядом лежит; иначе шаг честно пропускается).
# Пути Хаффмана и дельты сравниваются и по тексту NASM-исходника, и побайтово
# с .rodata собранного x86-64 объекта — поэтому здесь собирается build/x86/huff.o.
check-tables: $(addprefix $(BUILD)/,crc32.o sha256.o b64.o huff.o delta.o deflate.o inflate.o pack.o objmodel.o refs.o packread.o odb.o history.o)
	@if [ -f "$(X86DIR)/src/sha256.asm" ] && [ -f "$(X86DIR)/src/b64.asm" ]; then \
	  mkdir -p $(BUILD)/x86; \
	  $(NASM) -f elf64 -o $(BUILD)/x86/huff.o $(X86DIR)/src/huff.asm || exit 1; \
	  $(NASM) -f elf64 -o $(BUILD)/x86/deflate.o $(X86DIR)/src/deflate.asm || exit 1; \
	  $(NASM) -f elf64 -o $(BUILD)/x86/inflate.o $(X86DIR)/src/inflate.asm || exit 1; \
	  $(NASM) -f elf64 -o $(BUILD)/x86/pack.o $(X86DIR)/src/pack.asm || exit 1; \
	  $(NASM) -f elf64 -o $(BUILD)/x86/objmodel.o $(X86DIR)/src/objmodel.asm || exit 1; \
	  $(NASM) -f elf64 -o $(BUILD)/x86/refs.o $(X86DIR)/src/refs.asm || exit 1; \
	  $(NASM) -f elf64 -o $(BUILD)/x86/packread.o $(X86DIR)/src/packread.asm || exit 1; \
	  $(NASM) -f elf64 -o $(BUILD)/x86/odb.o $(X86DIR)/src/odb.asm || exit 1; \
	  $(NASM) -f elf64 -o $(BUILD)/x86/history.o $(X86DIR)/src/history.asm || exit 1; \
	  $(PYTHON) tools/check_tables.py --objdir $(BUILD) --x86dir $(X86DIR) \
	      --objcopy $(OBJCOPY) --x86objdir $(BUILD)/x86; \
	else \
	  echo "check-tables: SKIP — нет x86-64 ядра в $(X86DIR)"; \
	fi

# Дифференциальный прогон: оба ядра считают одинаковый набор случаев и печатают
# сырой поток результатов, потоки сравниваются байт в байт. Набор случаев —
# один и тот же: сгенерированные .inc в двух диалектах (GNU as и nasm).
$(BUILD)/a64diff.o: tools/a64diff.S tests/harness_util.inc $(VECINC) | $(BUILD)
	$(AS) -I . -o $@ $<

$(BUILD)/a64diff: $(BUILD)/a64diff.o $(MODULE_OBJS)
	$(LD) -o $@ $^ -e _start

diff-x86: $(BUILD)/a64diff $(VECINC) $(VENASM)
	@if [ ! -f "$(X86DIR)/src/sha1.asm" ]; then \
	  echo "diff-x86: SKIP — нет x86-64 ядра в $(X86DIR)"; exit 0; \
	fi; \
	mkdir -p $(BUILD)/x86; \
	for m in $(X86MODULES); do \
	  $(NASM) -f elf64 -o $(BUILD)/x86/$$m.o $(X86DIR)/src/$$m.asm || exit 1; \
	done; \
	$(NASM) -f elf64 -o $(BUILD)/x86/x86stubs.o tools/x86stubs.asm || exit 1; \
	$(NASM) -f elf64 -I $(BUILD)/ -o $(BUILD)/x86/x86diff.o tools/x86diff.asm || exit 1; \
	$(X86LD) -o $(BUILD)/x86diff $(BUILD)/x86/x86diff.o $(BUILD)/x86/x86stubs.o \
	  $(addprefix $(BUILD)/x86/,$(addsuffix .o,$(X86MODULES))) || exit 1; \
	$(BUILD)/x86diff > $(BUILD)/diff_x86.bin || { echo "diff-x86: FAIL — драйвер x86-64 упал"; exit 1; }; \
	$(QEMU) $(BUILD)/a64diff > $(BUILD)/diff_a64.bin || { echo "diff-x86: FAIL — драйвер AArch64 упал"; exit 1; }; \
	echo "diff-x86: поток $$(wc -c < $(BUILD)/diff_x86.bin) байт"; \
	if cmp -s $(BUILD)/diff_x86.bin $(BUILD)/diff_a64.bin; then \
	  echo "diff-x86: PASS — x86-64 и AArch64 дают одинаковые байты"; \
	else \
	  echo "diff-x86: FAIL — потоки разошлись"; \
	  cmp -l $(BUILD)/diff_x86.bin $(BUILD)/diff_a64.bin | head -5; exit 1; \
	fi

# --- партия 7: C-API ядра и сборка драйвера --------------------------------
# Обёртки со структурным выходом (src/capi.S, перенос src/capi.asm): 21
# символ *_s. Харнесса у модуля нет — его проверяют C-тест ниже и сам драйвер.
CAPI    := $(BUILD)/capi.o
DRIVER  := $(BUILD)/minigit_a64

$(CAPI): src/capi.S | $(BUILD)
	$(AS) -o $@ $<

# C-тест обёрток: каждая обёртка зовётся из C так же, как её зовёт драйвер
# (запрос — указатель), поля структуры результата сверяются поштучно.
$(BUILD)/test_capi: tests/capi.c $(CAPI) $(MODULE_OBJS) | $(BUILD)
	$(CC_A64) $(CFLAGS_A64) -I $(MINIGITDIR) -o $@ tests/capi.c $(CAPI) $(MODULE_OBJS)

test-capi: $(BUILD)/test_capi
	@$(QEMU) $(BUILD)/test_capi

# Драйвер основного проекта (minigit/minigit.c + kernel.h) под aarch64 БЕЗ
# правок: ядро — те же объекты модулей плюс capi.o, ABI — AAPCS64.
$(DRIVER): $(MINIGITDIR)/minigit.c $(MINIGITDIR)/kernel.h $(MODULE_OBJS) $(CAPI)
	$(CC_A64) $(CFLAGS_A64) -I $(MINIGITDIR) -o $@ $(MINIGITDIR)/minigit.c \
	    $(MODULE_OBJS) $(CAPI)

driver: $(DRIVER)
	@echo "driver: $(DRIVER) — $$(wc -c < $(DRIVER)) байт, AArch64"

# Бенчмарк на AArch64 против НАСТОЯЩЕГО git той же архитектуры: sysroot из
# ports.ubuntu.com (без root) + оба бинаря под одним qemu-aarch64 на одних
# фикстурах. Цифры — build/bench-aarch64-report.md, JSON —
# build/bench_aarch64.json. Абсолютные мс qemu не переносимы, отношения — да.
bootstrap-sysroot:
	scripts/bootstrap-sysroot-arm64.sh

bench-aarch64: $(DRIVER)
	scripts/bench-aarch64.sh

# Те же операции, но на подключённом телефоне (adb): только наш бинарь —
# git на телефоне нет. Нужен build/minigit_android (make android) и
# фикстуры из bench-aarch64.
bench-aarch64-phone:
	scripts/bench-aarch64-phone.sh

# Баланс кадра стека: SP обязан вернуться к исходному значению на каждом ret.
# Харнессы такую ошибку не видят (значения сходятся, портится стек вызывающего),
# а C-драйвер на ней падает — поэтому проверка статическая и отдельная.
check-frames:
	$(PYTHON) tools/check_frames.py src

# Интеграционный тест «наш aarch64-драйвер против настоящего git» на временных
# репозиториях (git зовётся только тестом, программа его не зовёт).
integration: $(DRIVER)
	scripts/integration.sh $(QEMU) $(DRIVER)

# Android-бинарь через NDK и прогон на подключённом телефоне (adb).
android:
	scripts/android-build.sh

android-test:
	scripts/android-build.sh --device

batch7: test check-tables diff-x86 check-frames test-capi integration

# Разбор кода (срез 42–43 основного проекта): все анализаторы по этому каталогу.
# Скрипт лежит в основном проекте (tools/analyzers.sh), инструменты ставятся там же
# (tools/analyzers-install.sh), каждый прогон идёт через tools/memguard.sh.
analyze:
	bash ../tools/analyzers.sh $(CURDIR)

# clean не трогает build/toolchain (иначе снесёт скачанный кросс-инструментарий
# и его .deb-ы: их повторное получение требует сети).
clean:
	rm -f $(BUILD)/*.o $(BUILD)/vectors.inc $(BUILD)/vectors_*.inc $(HARNESS) \
	      $(BUILD)/*.bin $(BUILD)/dbg_* $(BUILD)/x86diff $(BUILD)/a64diff $(BUILD)/*.log
	rm -rf $(BUILD)/x86 $(BUILD)/*.rodata
	rm -f $(BUILD)/minigit_a64 $(BUILD)/test_capi