#!/bin/bash
# Прогон всех собранных харнессов на ПОДКЛЮЧЁННОМ Android-устройстве через adb.
#   ADB=~/Android/Sdk/platform-tools/adb scripts/device-test.sh
#   (или ANDROID_HOME=~/Android/Sdk scripts/device-test.sh)
# Харнессы — статические ELF AArch64 без libc, запускаются на Android как есть.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
ADB=${ADB:-${ANDROID_HOME:-$HOME/Android/Sdk}/platform-tools/adb}
[ -x "$ADB" ] || ADB=$(command -v adb || true)
[ -n "$ADB" ] || { echo "device-test: adb не найден (задайте ADB=...)" >&2; exit 2; }
T=/data/local/tmp/minigit-aarch64
SERIAL=${SERIAL:-$("$ADB" devices 2>/dev/null | awk 'NR>1 && $2=="device" {print $1; exit}')}
[ -n "$SERIAL" ] || { echo "device-test: нет устройства в состоянии device" >&2; "$ADB" devices -l; exit 3; }
echo "adb:    $ADB"
echo "serial: $SERIAL"
echo "--- устройство ---"
for p in ro.product.model ro.build.version.release ro.product.cpu.abi; do
  v=$(timeout 20 "$ADB" -s "$SERIAL" shell getprop "$p" 2>/dev/null | tr -d "\r"); echo "  $p: $v"; done
v=$(timeout 20 "$ADB" -s "$SERIAL" shell uname -m 2>/dev/null | tr -d "\r"); echo "  uname -m: $v"

timeout 30 "$ADB" -s "$SERIAL" shell "mkdir -p $T" >/dev/null 2>&1
fails=0; total=0
for n in crc32 adler32 sha1 sha256 b64 ofsdelta delta huff deflate inflate pack objmodel refs idxhash packread odb odbio history; do
  h=$ROOT/build/harness_$n
  [ -f "$h" ] || { echo "== $n: нет $h (сначала make)"; fails=$((fails+1)); continue; }
  timeout 60 "$ADB" -s "$SERIAL" push "$h" "$T/harness_$n" >/dev/null 2>&1 || { echo "== $n: push FAIL"; fails=$((fails+1)); continue; }
  out=$(timeout 180 "$ADB" -s "$SERIAL" shell "chmod 755 $T/harness_$n && $T/harness_$n; echo RC=\$?" 2>&1 | tr -d "\r")
  rc=$(printf "%s\n" "$out" | sed -n "s/^RC=//p" | tail -1)
  msg=$(printf "%s\n" "$out" | grep -v "^RC=" | tail -1)
  total=$((total+1))
  echo "== $n: rc=$rc | $msg"
  [ "$rc" = "0" ] || fails=$((fails+1));
done
echo
if [ "$fails" -eq 0 ]; then echo "device-test: PASS — $total харнессов на устройстве"; else echo "device-test: FAIL ($fails из $total)"; exit 1; fi