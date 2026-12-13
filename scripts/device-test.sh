#!/bin/bash
# Прогон собранных харнессов на ПОДКЛЮЧЁННОМ Android-устройстве через adb.
# Требует adb-сервер, который видит устройство (обычно запущен на хосте).
#   ANDROID_HOME=~/Android/Sdk   ADB_SERVER=127.0.0.1:5037 ./scripts/device-test.sh
# Если adb-сервер уже работает на хосте, клиент из песочницы ходит к нему по сети.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
ADB=${ADB:-${ANDROID_HOME:-$HOME/Android/Sdk}/platform-tools/adb}
[ -x "$ADB" ] || ADB=$(command -v adb || true)
[ -n "$ADB" ] || { echo "device-test: adb не найден (задайте ADB=...)" >&2; exit 2; }
TMP=/data/local/tmp/minigit-aarch64

echo "adb: $ADB"
"$ADB" devices -l 2>/dev/null | sed -n "2,4p"
serial=$("$ADB" devices 2>/dev/null | awk "NR>1 && \$2==\"device\" {print \$1; exit}")
[ -n "$serial" ] || { echo "device-test: нет устройства в состоянии device (adb devices)" >&2; exit 3; }
echo "serial: $serial"

echo "--- устройство ---"
"$ADB" -s "$serial" shell getprop ro.product.model 2>/dev/null | tr -d "\r" | sed "s/^/  модель: /"
"$ADB" -s "$serial" shell getprop ro.build.version.release 2>/dev/null | tr -d "\r" | sed "s/^/  android: /"
"$ADB" -s "$serial" shell uname -m 2>/dev/null | tr -d "\r" | sed "s/^/  arch: /"

"$ADB" -s "$serial" shell mkdir -p "$TMP" 2>/dev/null
fails=0
for h in "$ROOT"/build/harness_*; do
  case "$h" in *.o) continue;; esac
  name=$(basename "$h")
  case "$h" in *.debug) continue;; esac
  [ -f "$h" ] || continue
  "$ADB" -s "$serial" push -q "$h" "$TMP/$name" >/dev/null 2>&1 || { echo "FAIL $name: push" >&2; fails=$((fails+1)); continue; }
  "$ADB" -s "$serial" shell chmod 755 "$TMP/$name" 2>/dev/null
  rc=$("$ADB" -s "$serial" shell "$TMP/$name" 2>/dev/null | tr -d "\r" | tail -1)
  code=$("$ADB" -s "$serial" shell "echo \$?" 2>/dev/null | tr -d "\r")
  echo "--- $name ---"
  echo "  rc: $code"
  case "$code" in
    0) echo "  $name: PASS (устройство)";;
    *) echo "  $name: FAIL rc=$code"; fails=$((fails+1));;
  esac
done
echo
if [ "$fails" -eq 0 ]; then echo "device-test: PASS"; else echo "device-test: FAIL ($fails)"; exit 1; fi
