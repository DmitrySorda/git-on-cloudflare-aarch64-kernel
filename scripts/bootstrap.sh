#!/bin/bash
# Локальный кросс-инструментарий для AArch64 без root:
#   apt-get download qemu-user binutils-aarch64-linux-gnu -> dpkg-deb -x
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
TC=$ROOT/build/toolchain
mkdir -p "$TC"; cd "$TC" || exit 1
need=""
for b in aarch64-linux-gnu-as aarch64-linux-gnu-ld qemu-aarch64; do
  [ -x "$TC/root/usr/bin/$b" ] || need=1
done
if [ -n "$need" ]; then
  if ! ls ./*.deb >/dev/null 2>&1; then
    apt-get download qemu-user binutils-aarch64-linux-gnu || { echo "bootstrap: нет сети или пакетов" >&2; exit 2; }
  fi
  for d in ./*.deb; do dpkg-deb -x "$d" root; done
fi
"$TC/root/usr/bin/aarch64-linux-gnu-as" --version | head -1
LD_LIBRARY_PATH="$TC/root/usr/lib/x86_64-linux-gnu:$TC/root/usr/lib" "$TC/root/usr/bin/qemu-aarch64" --version | head -1
echo "bootstrap: ok ($TC)"
