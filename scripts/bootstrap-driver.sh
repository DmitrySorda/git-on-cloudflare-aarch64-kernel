#!/bin/bash
# Локальный кросс-компилятор C для AArch64 (без root) — к уже скачанному
# binutils+qemu из scripts/bootstrap.sh добавляет gcc и libc для сборки самого
# драйвера (minigit/minigit.c) под aarch64-linux-gnu:
#   apt-get download gcc-15-aarch64-linux-gnu cpp-15-aarch64-linux-gnu
#       libgcc-15-dev-arm64-cross libgcc-s1-arm64-cross
#       libc6-arm64-cross libc6-dev-arm64-cross linux-libc-dev-arm64-cross
#   dpkg-deb -x <deb> build/toolchain/root
# Всё, включая симлинк без версии (aarch64-linux-gnu-gcc), лежит в
# build/toolchain — вне git (build/ в .gitignore).
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
TC=$ROOT/build/toolchain
mkdir -p "$TC"; cd "$TC" || exit 1

PKGS="gcc-15-aarch64-linux-gnu cpp-15-aarch64-linux-gnu \
      libgcc-15-dev-arm64-cross libgcc-s1-arm64-cross \
      libc6-arm64-cross libc6-dev-arm64-cross linux-libc-dev-arm64-cross"

if [ ! -x "$TC/root/usr/bin/aarch64-linux-gnu-gcc" ] && \
   ! ls "$TC/root/usr/bin/aarch64-linux-gnu-gcc-"* >/dev/null 2>&1; then
  if ! ls ./*aarch64-linux-gnu-gcc-15*.deb >/dev/null 2>&1 && \
     ! ls ./*arm64-cross*.deb >/dev/null 2>&1; then
    # shellcheck disable=SC2086
    apt-get download $PKGS || { echo "bootstrap-driver: нет сети или пакетов" >&2; exit 2; }
  fi
  for d in ./*aarch64-linux-gnu*.deb ./*arm64-cross*.deb; do
    [ -e "$d" ] || continue
    dpkg-deb -x "$d" root || exit 1
  done
fi

# Симлинк без версии: Makefile зовёт $(TC)/aarch64-linux-gnu-gcc.
if [ ! -e "$TC/root/usr/bin/aarch64-linux-gnu-gcc" ]; then
  v=""
  for c in "$TC"/root/usr/bin/aarch64-linux-gnu-gcc-[0-9]*; do
    [ -e "$c" ] || continue
    v=$(basename "$c")
    break
  done
  [ -n "$v" ] && ln -sf "$v" "$TC/root/usr/bin/aarch64-linux-gnu-gcc"
fi
[ -x "$TC/root/usr/bin/aarch64-linux-gnu-gcc" ] || {
  echo "bootstrap-driver: кросс-gcc не появился" >&2; exit 2; }

export LD_LIBRARY_PATH="$TC/root/usr/lib/x86_64-linux-gnu:$TC/root/usr/lib"
"$TC/root/usr/bin/aarch64-linux-gnu-gcc" --version | head -1
printf '#include <stdio.h>\nint main(void){printf("aarch64 ok\\n");return 0;}\n' > "$TC/smoke.c"
"$TC/root/usr/bin/aarch64-linux-gnu-gcc" -O2 -static -fno-pie -no-pie \
    -o "$TC/smoke" "$TC/smoke.c" || { echo "bootstrap-driver: сборка не идёт" >&2; exit 2; }
out=$("$TC/root/usr/bin/qemu-aarch64" "$TC/smoke") || { echo "bootstrap-driver: qemu не запускает" >&2; exit 2; }
echo "bootstrap-driver: ok ($TC) — $out"
