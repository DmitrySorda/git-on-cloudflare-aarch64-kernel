#!/bin/bash
# bootstrap-sysroot-arm64.sh — sysroot с НАСТОЯЩИМ git под AArch64, без root.
#
# apt-get с --add-architecture без root не годится (dpkg --add-architecture
# пишет в /var/lib/dpkg), поэтому apt получает собственную конфигурацию:
#   sources.list — только ports.ubuntu.com с [arch=arm64];
#   Dir::State, Dir::Cache, Dir::State::status=/dev/null — всё в build/.
# Затем apt-get download забирает пакеты git вместе с замыканием зависимостей
# (apt-get -s install git --no-install-recommends), а dpkg-deb -x раскладывает
# их в build/sysroot-arm64. Симлинки lib->usr/lib и т.п. нужны, потому что
# Ubuntu собран с merged /usr, а dpkg-deb -x их не создаёт.
#
#   scripts/bootstrap-sysroot-arm64.sh            # один раз
#   scripts/bootstrap-sysroot-arm64.sh --force    # перекачать и разложить заново
#
# Всё лежит в build/ (вне git). Сеть нужна только здесь; бенчмарку — нет.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
APT=$ROOT/build/arm64-apt
DEBS=$ROOT/build/debs-arm64
SYSROOT=$ROOT/build/sysroot-arm64
QEMU=$ROOT/build/toolchain/root/usr/bin/qemu-aarch64
SUITE=${SUITE:-resolute}
MIRROR=${MIRROR:-http://ports.ubuntu.com/ubuntu-ports}
FORCE=0
for a in "$@"; do
  case "$a" in
    --force) FORCE=1 ;;
    -h|--help) sed -n "2,20p" "$0"; exit 0 ;;
    *) echo "bootstrap-sysroot-arm64: неизвестный аргумент $a" >&2; exit 2 ;;
  esac
done

export LC_ALL=C
export DEBIAN_FRONTEND=noninteractive
mkdir -p "$APT/state/lists/partial" "$APT/cache/archives/partial" "$DEBS" || exit 1

cat > "$APT/sources.list" <<EOF
deb [arch=arm64] $MIRROR $SUITE main universe
deb [arch=arm64] $MIRROR $SUITE-updates main universe
EOF

OPTS="-o Dir::Etc::sourcelist=$APT/sources.list -o Dir::Etc::sourceparts=- 
      -o Dir::State=$APT/state -o Dir::State::status=/dev/null 
      -o Dir::Cache=$APT/cache -o APT::Architecture=arm64 
      -o APT::Get::List-Cleanup=0 -o Debug::NoLocking=1 -o Acquire::Retries=2"

if [ "$FORCE" = 1 ]; then rm -rf "$SYSROOT" "$DEBS"; fi
[ -d "$APT/state/lists" ] || mkdir -p "$APT/state/lists/partial"
have_lists=0
ls "$APT/state/lists/"*_Packages >/dev/null 2>&1 && have_lists=1
if [ "$FORCE" = 1 ] || [ "$have_lists" = 0 ]; then
  echo "bootstrap-sysroot-arm64: apt-get update ($SUITE, arm64)"
  # shellcheck disable=SC2086
  timeout 600 apt-get $OPTS update || { echo "bootstrap-sysroot-arm64: apt-get update не прошёл (сеть?)" >&2; exit 2; }
fi

have_debs=0
for d in "$DEBS"/git_*.deb; do
  [ -f "$d" ] && have_debs=1
done
if [ "$FORCE" = 1 ] || [ "$have_debs" = 0 ]; then
  # shellcheck disable=SC2086
  pkgs=$(apt-get $OPTS -s --no-install-recommends install git | awk "/^Inst /{print $2}")
  [ -n "$pkgs" ] || { echo "bootstrap-sysroot-arm64: apt не нашёл пакет git для arm64" >&2; exit 2; }
  echo "bootstrap-sysroot-arm64: скачиваю $(echo $pkgs | wc -w) пакетов в build/debs-arm64"
  ( cd "$DEBS" && timeout 900 apt-get $OPTS download $pkgs ) || { echo "bootstrap-sysroot-arm64: download не прошёл" >&2; exit 2; }
fi

if [ "$FORCE" = 1 ] || [ ! -x "$SYSROOT/usr/bin/git" ]; then
  rm -rf "$SYSROOT"; mkdir -p "$SYSROOT"
  n=0
  for d in "$DEBS"/*.deb; do
    [ -e "$d" ] || continue
    dpkg-deb -x "$d" "$SYSROOT" || { echo "bootstrap-sysroot-arm64: dpkg-deb -x $d не прошёл" >&2; exit 2; }
    n=$((n + 1))
  done
  echo "bootstrap-sysroot-arm64: распаковано $n .deb"
fi

# merged /usr: dpkg-deb -x не создаёт симлинки /lib -> usr/lib и /bin -> usr/bin,
# а интерпретатор git внутри .deb — /lib/ld-linux-aarch64.so.1.
for d in lib lib64 bin sbin libexec share; do
  if [ -d "$SYSROOT/usr/$d" ] && [ ! -e "$SYSROOT/$d" ]; then ln -s "usr/$d" "$SYSROOT/$d"; fi
done

[ -x "$QEMU" ] || { echo "bootstrap-sysroot-arm64: нет $QEMU — scripts/bootstrap.sh" >&2; exit 2; }
v=$(timeout 120 "$QEMU" -L "$SYSROOT" "$SYSROOT/usr/bin/git" --version 2>&1) || {
  echo "bootstrap-sysroot-arm64: arm64-git не запускается под qemu: $v" >&2; exit 2; }
echo "bootstrap-sysroot-arm64: ok — $v под $("$QEMU" --version | head -1)"
