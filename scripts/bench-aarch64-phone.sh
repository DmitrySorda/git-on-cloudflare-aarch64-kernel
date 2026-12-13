#!/bin/bash
# bench-aarch64-phone.sh — те же операции, но абсолютные времена на ЖИВОМ
# AArch64-телефоне (adb) — для нашего бинаря. git на телефоне нет (нужна сборка
# под bionic), поэтому телефонная колонка — только «наш»: она показывает,
# чего стоят операции на настоящем железе, а не под qemu.
#
#   scripts/bench-aarch64.sh                 # фикстуры и замеры под qemu
#   scripts/android-build.sh                 # build/minigit_android
#   scripts/bench-aarch64-phone.sh           # числа с телефона
#   ADB=... SERIAL=... scripts/bench-aarch64-phone.sh
#
# Методика: каждая команда гоняется N раз ВНУТРИ одного adb shell (процесс
# мини-гита стартует N раз), общее время меряется на хосте; из него вычитается
# такой же цикл с пустой командой — так уходит плата за adb и за сам цикл
# оболочки. Медиана из 5 таких пачек. Числа включают запуск процесса (fork+exec),
# как их видит потребитель; сравнивать их с qemu-таблицей нельзя — только
# смотреть, насколько железо быстрее эмуляции.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)

ADB=${ADB:-${ANDROID_HOME:-$HOME/Android/Sdk}/platform-tools/adb}
[ -x "$ADB" ] || ADB=$(command -v adb || true)
[ -n "${ADB:-}" ] || { echo "bench-aarch64-phone: adb не найден (ADB=...)" >&2; exit 2; }
BIN=${BIN:-$ROOT/build/minigit_android}
FIX=$ROOT/build/bench-aarch64/fixtures
WORK=$ROOT/build/bench-aarch64
JSON=${JSON:-$ROOT/build/bench_aarch64_phone.json}
TABLE=${TABLE:-$ROOT/build/bench-aarch64-phone-table.md}
RUNS=${RUNS:-5}
ITER=${ITER:-10}
ITER_BULK=${ITER_BULK:-5}
T=/data/local/tmp/mgbench

die() { echo "bench-aarch64-phone: $*" >&2; exit 2; }

[ -x "$BIN" ] || die "нет $BIN (scripts/android-build.sh)"
[ -d "$FIX/packed/.git" ] || die "нет фикстур в $FIX (сначала scripts/bench-aarch64.sh)"

export LC_ALL=C

# Отпечаток бинаря: minigit.c правится другими срезами, числа должны быть
# привязаны к конкретной сборке.
BIN_SHA=$(sha256sum "$BIN")
BIN_SHA=${BIN_SHA%% *}
BIN_SIZE=$(wc -c < "$BIN" | tr -d " ")

SERIAL=${SERIAL:-}
if [ -z "$SERIAL" ]; then
  SERIAL=$("$ADB" devices 2>/dev/null | awk "NR>1 && \$2==\"device\" {print \$1; exit}")
fi
[ -n "$SERIAL" ] || { "$ADB" devices -l; die "нет устройства в состоянии device" ; }

echo "bench-aarch64-phone: adb $ADB, serial $SERIAL"
for p in ro.product.model ro.build.version.release ro.product.cpu.abi; do
  v=$(timeout 30 "$ADB" -s "$SERIAL" shell getprop "$p" 2>/dev/null | tr -d "\r")
  echo "  $p: $v"
done

# --- время ---------------------------------------------------------------
now_us() {
  local t=${EPOCHREALTIME-}
  if [ -n "$t" ]; then t=${t/./}; t=${t/,/}; printf "%s" "$((10#$t))";
  else printf "%s" "$(( $(date +%s%N) / 1000 ))"; fi
}

median() {
  local n
  n=$(printf "%s\n" "$@" | wc -l)
  printf "%s\n" "$@" | sort -n | sed -n "$(( (n + 1) / 2 ))p"
}

# Один цикл на телефоне: команда исполняется N раз, время — вокруг adb-вызова.
run_loop() {  # $1 = итераций, $2 = команда для sh телефона; печатает мкс
  local n=$1 cmd=$2 script t0 t1
  script=$(printf "cd %s || exit 1; i=0; while [ \"\$i\" -lt %d ]; do %s; i=\$((i+1)); done" "$T" "$n" "$cmd")
  t0=$(now_us)
  timeout 600 "$ADB" -s "$SERIAL" shell "$script" >/dev/null 2>&1
  t1=$(now_us)
  printf "%s" "$(( t1 - t0 ))"
}

# --- выкладка на телефон -------------------------------------------------
echo "bench-aarch64-phone: выкладываю в $T"
timeout 60 "$ADB" -s "$SERIAL" shell "rm -rf $T && mkdir -p $T/fixtures" >/dev/null 2>&1 || die "не создать $T"
timeout 120 "$ADB" -s "$SERIAL" push "$BIN" "$T/minigit" >/dev/null 2>&1 || die "push minigit не прошёл"
timeout 60 "$ADB" -s "$SERIAL" shell "chmod 755 $T/minigit" >/dev/null 2>&1

mkdir -p "$WORK/tmp"
for name in packed loose big ours; do
  [ -d "$FIX/$name/.git" ] || die "нет фикстуры $FIX/$name"
  timeout 300 "$ADB" -s "$SERIAL" push "$FIX/$name" "$T/fixtures/$name" >/dev/null 2>&1 ||
    die "push фикстуры $name не прошёл"
  git -C "$FIX/$name" cat-file --batch-all-objects --batch-check 2>/dev/null | cut -d" " -f1 > "$WORK/tmp/shas-$name.txt"
  timeout 120 "$ADB" -s "$SERIAL" push "$WORK/tmp/shas-$name.txt" "$T/shas-$name.txt" >/dev/null 2>&1 ||
    die "push списка объектов $name не прошёл"
  echo "  фикстура $name выложена ($(wc -l < "$WORK/tmp/shas-$name.txt" | tr -d " ") объектов)"
done

# --- список операций (тот же, что в scripts/bench-aarch64.sh) -------------
COMMANDS=$(cat <<"EOF"
rev-parse HEAD|P|rev-parse HEAD
rev-list --count HEAD|P|rev-list --count HEAD
for-each-ref refname+objectname|P|for-each-ref "--format=%(refname) %(objectname)"
for-each-ref %(objectname:short)|P|for-each-ref "--format=%(objectname:short)"
cat-file -t HEAD|P|cat-file -t HEAD
cat-file -s HEAD|P|cat-file -s HEAD
cat-file -p HEAD|P|cat-file -p HEAD
cat-file --batch-check (все)|B|cat-file --batch-check
cat-file --batch (все тела)|B|cat-file --batch
EOF
)

ROWS=$WORK/phone-rows.tsv
: > "$ROWS"

echo "bench-aarch64-phone: пустой цикл (плата за adb и оболочку)"
local_base=""
for ((i = 0; i < RUNS; i++)); do local_base="$local_base $(run_loop "$ITER" ":")"; done
# shellcheck disable=SC2086
BASE=$(median $local_base)
echo "  пустой цикл x$ITER: $((BASE / 1000)) мс"

# Список команд кладём в массив: adb shell сам читает stdin, поэтому здесь
# (в отличие от цикла с here-string) он не может съесть следующие строки.
mapfile -t CMDLIST <<< "$COMMANDS"

for name in packed loose big ours; do
  echo "== $name"
  for cline in "${CMDLIST[@]}"; do
    IFS="|" read -r label kind args <<< "$cline"
    [ -n "${label:-}" ] || continue
    if [ "$kind" = B ]; then
      cmd="./minigit -C fixtures/$name $args < shas-$name.txt"
      iter=$ITER_BULK
    else
      cmd="./minigit -C fixtures/$name $args"
      iter=$ITER
    fi
    # Сверка вывода: md5 НА ТЕЛЕФОНЕ и на хосте. Сравнивать файлы, снятые
    # через adb shell, нельзя: adb переводит \n в \r\n, а tr -d "\r" тогда
    # съедает настоящие CR из тел объектов (на packed так и было: 2 байта).
    got=$(timeout 120 "$ADB" -s "$SERIAL" shell "cd $T && $cmd | md5sum" 2>/dev/null | tr -d "\r" | awk "{print \$1}")
    if [ "$kind" = B ]; then
      want=$(eval "git -C '$FIX/$name' $args" < "$WORK/tmp/shas-$name.txt" 2>/dev/null | md5sum | awk "{print \$1}")
    else
      want=$(eval "git -C '$FIX/$name' $args" 2>/dev/null | md5sum | awk "{print \$1}")
    fi
    if [ "$got" = "$want" ]; then match="="; else match="≠"; fi

    vals=""
    for ((i = 0; i < RUNS; i++)); do vals="$vals $(run_loop "$iter" "$cmd")"; done
    # shellcheck disable=SC2086
    raw=$(median $vals)
    net=$(( (raw - BASE) / iter ))
    [ "$net" -lt 0 ] && net=0
    printf "%s\t%s\t%s\t%s\t%s\t%d\t%d\n" \
      "$name" "$label" "$net" "$raw" "$match" "$iter" "$(wc -l < "$WORK/tmp/shas-$name.txt" | tr -d " ")" >> "$ROWS"
    echo "  $label: $((net / 1000)) мс (сырой цикл x$iter: $((raw / 1000)) мс, вывод $match)"
  done
done

python3 - "$ROWS" "$JSON" "$TABLE" "$BASE" "$ITER" "$SERIAL" "$BIN_SHA" "$BIN_SIZE" <<"PY"
import datetime, json, sys

rows_path, json_path, table_path = sys.argv[1:4]
base, iters, serial = int(sys.argv[4]), int(sys.argv[5]), sys.argv[6]
bin_sha, bin_size = sys.argv[7], int(sys.argv[8])

rows = []
for line in open(rows_path, encoding="utf-8"):
    line = line.rstrip("\n")
    if not line:
        continue
    fx, label, net, raw, match, it, objs = line.split("\t")
    rows.append({
        "fixture": fx,
        "command": label,
        "ours_ms": int(net) / 1000.0,
        "loop_raw_ms": int(raw) / 1000.0,
        "output": match,
        "iterations": int(it),
        "objects": int(objs),
    })

lines = [
    "| фикстура | команда | наш на телефоне, мс | вывод |",
    "| --- | --- | ---: | :---: |",
]
for r in rows:
    lines.append("| %s | %s | %.2f | %s |" % (r["fixture"], r["command"], r["ours_ms"], r["output"]))
table = "\n".join(lines) + "\n"

mismatch = [r for r in rows if r["output"] == "≠"]
payload = {
    "generated": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "device_serial": serial,
    "binary_sha256": bin_sha,
    "binary_bytes": bin_size,
    "method": ("N запусков внутри одного adb shell, медиана из 5 пачек, минус "
               "такой же пустой цикл (плата за adb и оболочку); числа включают "
               "fork+exec процесса, как их видит потребитель"),
    "iterations": iters,
    "empty_loop_ms": base / 1000.0,
    "rows": rows,
    "output_mismatch": len(mismatch),
}
with open(json_path, "w", encoding="utf-8") as fh:
    json.dump(payload, fh, ensure_ascii=False, indent=1)
    fh.write("\n")
with open(table_path, "w", encoding="utf-8") as fh:
    fh.write(table)

print("")
print(table)
print("Сверок: %d, выводы разошлись: %d." % (len(rows), len(mismatch)))
PY

echo ""
echo "bench-aarch64-phone: таблица -> $TABLE"
echo "bench-aarch64-phone: JSON    -> $JSON"
