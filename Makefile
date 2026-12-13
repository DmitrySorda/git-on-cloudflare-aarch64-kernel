TC      := $(CURDIR)/build/toolchain/root/usr/bin
LIBDIR  := $(CURDIR)/build/toolchain/root/usr/lib/x86_64-linux-gnu:$(CURDIR)/build/toolchain/root/usr/lib
AS      := $(TC)/aarch64-linux-gnu-as
LD      := $(TC)/aarch64-linux-gnu-ld
QEMU    := $(TC)/qemu-aarch64
PYTHON  ?= python3
BUILD   := build

export LD_LIBRARY_PATH := $(LIBDIR)

.PHONY: all test vectors bootstrap clean

all: test

bootstrap:
	scripts/bootstrap.sh

$(BUILD):
	mkdir -p $(BUILD)

vectors: | $(BUILD)
	$(PYTHON) tools/vectors.py --out $(BUILD)/vectors.inc

$(BUILD)/crc32.o: src/crc32.S | $(BUILD)
	$(AS) -o $@ $<

$(BUILD)/harness_crc32.o: tests/harness_crc32.S $(BUILD)/vectors.inc | $(BUILD)
	$(AS) -o $@ $<

$(BUILD)/harness_crc32: $(BUILD)/harness_crc32.o $(BUILD)/crc32.o
	$(LD) -o $@ $^ -e _start

test: vectors $(BUILD)/harness_crc32
	$(QEMU) $(BUILD)/harness_crc32; \
	rc=$$?; if [ $$rc -eq 0 ]; then echo "crc32: PASS"; else echo "crc32: FAIL, провалов $$rc"; exit 1; fi

clean:
	rm -rf $(BUILD)
