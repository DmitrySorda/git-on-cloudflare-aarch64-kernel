#!/bin/bash
# Сборка мини-гита под Android (NDK 27.3, aarch64-linux-android21-clang) и,
# по флагу --device, прогон на подключённом телефоне через adb.
#
#   scripts/android-build.sh            — только собрать build/minigit_android
#   scripts/android-build.sh --device   — собрать и прогнать на телефоне
#   ADB=... SERIAL=... scripts/android-build.sh --device  (по умолчанию
#     adb берётся из ~/Android/Sdk/platform-tools)
#
# Ядро (src/*.S) — без libc и без системных вызовов, объекты собираются тем же
# aarch64-linux-gnu-as, что и для qemu (ELF64 AArch64 совместим с Android),
# драйвер minigit.c + capi.o линкуются NDK-шным clang (bionic, PIE) — бинарь
# запускается на телефоне как есть; статическая сборка на этом ядре не годится
# (bionic требует выравнивания TLS-сегмента 64 байта).
#
# Что проверяется на телефоне (--device):
#   * init/hash-object -w/cat-file -t/-s/-p/for-each-ref/rev-parse/rev-list на
#     временном репозитории в /data/local/tmp — вывод сверяется с настоящим
#     git на хосте;
#   * репозиторий, который мини-гит ЗАПИСАЛ на телефоне, забирается обратно и
#     настоящий git делает по нему fsck --strict (обязан быть чистым).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
TC=$ROOT/build/toolchain/root/usr/bin
AS=$TC/aarch64-linux-gnu-as
NDK=${NDK:-${ANDROID_NDK_HOME:-$HOME/Android/Sdk/ndk/27.3.13750724}}
CC=$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin/aarch64-linux-android21-clang
BIN=$ROOT/build/minigit_android
MODULES="crc32 adler32 sha1 sha256 b64 ofsdelta delta huff deflate inflate pack objmodel refs idxhash packread odb odbio history"
MINIGITDIR=${MINIGITDIR:-$ROOT/../minigit}
DEVICE=0
for arg in "$@"; do
    case "$arg" in
        --device) DEVICE=1 ;;
        -h|--help) sed -n '2,20p' "$0"; exit 0 ;;
        *) echo "android-build: неизвестный аргумент $arg" >&2; exit 2 ;;
    esac
done

command -v "$AS" >/dev/null 2>&1 || [ -x "$AS" ] || {
    echo "android-build: нет $AS (scripts/bootstrap.sh)" >&2; exit 2; }
[ -x "$CC" ] || { echo "android-build: нет NDK clang в $CC" >&2; exit 2; }

echo "android-build: NDK $NDK"
echo "android-build: ядро — $AS, драйвер — $CC"

OBJS=""
for m in $MODULES; do
    o=$ROOT/build/$m.o
    [ -f "$o" ] || { echo "android-build: нет $o (make)" >&2; exit 2; }
    OBJS="$OBJS $o"
done
[ -f "$ROOT/build/capi.o" ] || { echo "android-build: нет build/capi.o (make driver)" >&2; exit 2; }

# Динамически (PIE), а не -static: bionic отказывается запускать статические
# бинари, у которых TLS-сегмент выровнен меньше 64 байт
# («executable's TLS segment is underaligned»), а статическая сборка NDK даёт
# именно такое выравнивание при наших объектах ядра.
# shellcheck disable=SC2086
$CC -O2 -fno-stack-protector -I "$MINIGITDIR" -o "$BIN" \
    "$MINIGITDIR/minigit.c" $OBJS "$ROOT/build/capi.o" || {
    echo "android-build: сборка не удалась" >&2; exit 1; }

echo "android-build: $BIN ($(wc -c <"$BIN") байт)"
file "$BIN" 2>/dev/null | sed 's/^/android-build: /'

[ "$DEVICE" -eq 1 ] || exit 0

ADB=${ADB:-${ANDROID_HOME:-$HOME/Android/Sdk}/platform-tools/adb}
[ -x "$ADB" ] || ADB=$(command -v adb || true)
[ -n "$ADB" ] || { echo "android-build: adb не найден (задайте ADB=...)" >&2; exit 2; }
SERIAL=${SERIAL:-$("$ADB" devices 2>/dev/null | awk 'NR>1 && $2=="device" {print $1; exit}')}
[ -n "$SERIAL" ] || { echo "android-build: нет устройства (adb devices)" >&2; "$ADB" devices -l; exit 3; }

REMOTE=/data/local/tmp/minigit-aarch64
export LC_ALL=C
PASS=0; FAIL=0
pass() { PASS=$((PASS + 1)); }
fail() { FAIL=$((FAIL + 1)); echo "FAIL: $*" >&2; }
dsh() { timeout 180 "$ADB" -s "$SERIAL" shell "$*" 2>&1 | tr -d '\r'; }

echo "android-build: устройство $SERIAL, каталог $REMOTE"
for p in ro.product.model ro.build.version.release ro.product.cpu.abi; do
    echo "  $p: $(timeout 20 "$ADB" -s "$SERIAL" shell getprop "$p" 2>/dev/null | tr -d '\r')"
done

# --- 1. репозиторий-эталон на хосте, собранный настоящим git ---------------
HOSTREPO=$ROOT/build/android/host-repo
rm -rf "$ROOT/build/android"; mkdir -p "$ROOT/build/android"
git init -q --initial-branch=main "$HOSTREPO"
git -C "$HOSTREPO" config user.email dev@example.com
git -C "$HOSTREPO" config user.name Device
printf 'alpha\n' >"$HOSTREPO/a.txt"
mkdir -p "$HOSTREPO/dir"
printf 'beta\n' >"$HOSTREPO/dir/b.txt"
git -C "$HOSTREPO" add -A
GIT_AUTHOR_DATE='1700000000 +0000' GIT_COMMITTER_DATE='1700000000 +0000' \
    git -C "$HOSTREPO" commit -qm 'первый коммит'
printf 'gamma\n' >"$HOSTREPO/a.txt"
GIT_AUTHOR_DATE='1700003600 +0000' GIT_COMMITTER_DATE='1700003600 +0000' \
    git -C "$HOSTREPO" commit -qam 'второй коммит'
git -C "$HOSTREPO" tag light
git -C "$HOSTREPO" tag -a ann -m 'annotated tag'

HEAD_SHA=$(git -C "$HOSTREPO" rev-parse HEAD)
COUNT=$(git -C "$HOSTREPO" rev-list --count HEAD)
REFS=$(git -C "$HOSTREPO" for-each-ref --format='%(refname) %(objectname) %(objecttype)')
TYPE=$(git -C "$HOSTREPO" cat-file -t HEAD)
SIZE=$(git -C "$HOSTREPO" cat-file -s HEAD)
BODY=$(git -C "$HOSTREPO" cat-file -p HEAD:a.txt)
LOGS=$(git -C "$HOSTREPO" log --format=%H)

dsh "rm -rf $REMOTE && mkdir -p $REMOTE" >/dev/null
timeout 120 "$ADB" -s "$SERIAL" push "$BIN" "$REMOTE/minigit" >/dev/null 2>&1 || {
    echo "android-build: push не удался" >&2; exit 4; }
dsh "chmod 755 $REMOTE/minigit && $REMOTE/minigit --version >/dev/null 2>&1; echo RC=\$?" >/dev/null
timeout 120 "$ADB" -s "$SERIAL" push "$HOSTREPO" "$REMOTE/repo" >/dev/null 2>&1 || {
    echo "android-build: push репозитория не удался" >&2; exit 4; }

check_dev() {  # check_dev <имя> <ожидаемое> <сравниваемое>...
    local name=$1 want=$2 got=$3
    if [ "$want" = "$got" ]; then pass; else fail "$name: ожидалось [$want], получено [$got]"; fi
}

echo 'android: 1) чтение репозитория, собранного git на хосте'
check_dev 'rev-parse HEAD' "$HEAD_SHA" \
    "$(dsh "$REMOTE/minigit -C $REMOTE/repo rev-parse HEAD")"
check_dev 'cat-file -t HEAD' "$TYPE" \
    "$(dsh "$REMOTE/minigit -C $REMOTE/repo cat-file -t HEAD")"
check_dev 'cat-file -s HEAD' "$SIZE" \
    "$(dsh "$REMOTE/minigit -C $REMOTE/repo cat-file -s HEAD")"
check_dev 'cat-file -p HEAD:a.txt' "$BODY" \
    "$(dsh "$REMOTE/minigit -C $REMOTE/repo cat-file -p HEAD:a.txt")"
check_dev 'for-each-ref' "$REFS" \
    "$(dsh "$REMOTE/minigit -C $REMOTE/repo for-each-ref --format='%(refname) %(objectname) %(objecttype)'")"
check_dev 'rev-list --count HEAD' "$COUNT" \
    "$(dsh "$REMOTE/minigit -C $REMOTE/repo rev-list --count HEAD")"
check_dev 'log --format=%H' "$LOGS" \
    "$(dsh "$REMOTE/minigit -C $REMOTE/repo log --format=%H")"
check_dev 'cat-file -t ann' 'tag' \
    "$(dsh "$REMOTE/minigit -C $REMOTE/repo cat-file -t ann")"
check_dev 'fsck (свой)' '' \
    "$(dsh "$REMOTE/minigit -C $REMOTE/repo fsck | tr -d '\n'")"

echo 'android: 2) запись репозитория на телефоне мини-гитом'
NEWREPO=$REMOTE/newrepo
dsh "rm -rf $NEWREPO" >/dev/null
check_dev 'init код' '0' "$(dsh "$REMOTE/minigit init -q $NEWREPO; echo RC=\$?" | sed -n 's/^RC=//p')"
dsh "printf 'device file\n' > $NEWREPO/f.txt" >/dev/null
NEWSHA=$(dsh "$REMOTE/minigit -C $NEWREPO hash-object -w f.txt")
HOSTSHA=$(printf 'device file\n' | git hash-object --stdin)
check_dev 'hash-object -w' "$HOSTSHA" "$NEWSHA"
check_dev 'cat-file -t записанного' 'blob' \
    "$(dsh "$REMOTE/minigit -C $NEWREPO cat-file -t $NEWSHA")"
check_dev 'cat-file -p записанного' 'device file' \
    "$(dsh "$REMOTE/minigit -C $NEWREPO cat-file -p $NEWSHA")"
check_dev 'for-each-ref в новом репозитории' '' \
    "$(dsh "$REMOTE/minigit -C $NEWREPO for-each-ref")"

echo 'android: 3) git на хосте читает то, что записал мини-гит на телефоне'
BACK=$ROOT/build/android/back-repo
rm -rf "$BACK"
timeout 120 "$ADB" -s "$SERIAL" pull "$NEWREPO" "$BACK" >/dev/null 2>&1 ||
    fail 'не удалось забрать репозиторий с телефона'
# fsck --strict: код 0 и ни одной ошибки; строки «dangling …» и «notice:»
# ошибкой не считаются — объект из hash-object -w пока ни на что не ссылается.
if git -C "$BACK" fsck --strict >"$ROOT/build/android/fsck.out" 2>&1; then
    errs=$(grep -v -E '^(dangling |notice:)' "$ROOT/build/android/fsck.out")
    if [ -z "$errs" ]; then
        pass
    else
        fail 'git fsck --strict по репозиторию с телефона выдал сообщения'
        printf '%s\n' "$errs" | head -5
    fi
else
    fail 'git fsck --strict по репозиторию с телефона не 0'
    head -5 "$ROOT/build/android/fsck.out"
fi
check_dev 'git видит объект телефона' 'blob' \
    "$(git -C "$BACK" cat-file -t "$NEWSHA" 2>&1)"
check_dev 'git читает тело объекта телефона' 'device file' \
    "$(git -C "$BACK" cat-file -p "$NEWSHA" 2>&1)"

dsh "rm -rf $REMOTE/repo" >/dev/null
echo
if [ "$FAIL" -eq 0 ]; then
    echo "android-build: PASS — на устройстве $PASS сверок (вывод и коды как у git)"
    exit 0
fi
echo "android-build: FAIL — провалов $FAIL из $((PASS + FAIL))" >&2
exit 1
