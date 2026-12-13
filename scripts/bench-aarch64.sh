#!/bin/bash
# bench-aarch64.sh — скорость мини-гита на AArch64 против НАСТОЯЩЕГО git 2.53
# той же архитектуры (пакет arm64 из ports.ubuntu.com, запуск — qemu-aarch64,
# user-mode).
#
# Обе стороны гоняются ОДНИМ И ТЕМ ЖЕ qemu-aarch64 с одним и тем же -L sysroot,
# на одних и тех же фикстурах, в одном окружении, медианой из RUNS прогонов
# (замер — время процесса целиком, как видит потребитель). Поэтому отношения
# «наш/git» осмысленны, а абсолютные миллисекунды — нет: qemu замедляет обе
# стороны, причём по-разному (динамический git против статического нашего
# бинаря на старте). Телефонные времена — scripts/bench-aarch64-phone.sh.
#
#   scripts/bootstrap-sysroot-arm64.sh   # sysroot с arm64-git — один раз
#   make driver                          # build/minigit_a64
#   scripts/bench-aarch64.sh             # таблица + build/bench_aarch64.json
#   scripts/bench-aarch64.sh --runs 7    # больше прогонов на медиану
#   scripts/bench-aarch64.sh --rebuild   # пересоздать фикстуры с нуля
#
# Фикстуры — те же, что у tools/bench_read.py основного проекта:
#   packed — клон этого репозитория с repack -ad + prune-packed;
#   loose  — маленький репозиторий без паков (все объекты свободные);
#   big    — синтетический ~1300 объектов с дельтами (глубина до 40);
#   ours   — репозиторий, который записал НАШ мини-гит под qemu
#            (init + hash-object -w + mktree + commit-tree + update-ref).
# Создаются настоящим x86-64 git и переиспользуются между прогонами
# (--rebuild — снести и создать заново): повторный запуск меряет те же данные.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)

QEMU=${QEMU:-$ROOT/build/toolchain/root/usr/bin/qemu-aarch64}
SYSROOT=${SYSROOT:-$ROOT/build/sysroot-arm64}
OURS=${OURS:-$ROOT/build/minigit_a64}
GITBIN=${GITBIN:-$SYSROOT/usr/bin/git}
WORK=${WORK:-$ROOT/build/bench-aarch64}
FIX=$WORK/fixtures
TMPHOST=$WORK/tmp
ROWS=$WORK/rows.tsv
META=$WORK/meta.txt
JSON=${JSON:-$ROOT/build/bench_aarch64.json}
TABLE=${TABLE:-$ROOT/build/bench-aarch64-table.md}
RUNS=${RUNS:-5}
REBUILD=0

while [ $# -gt 0 ]; do
  case "$1" in
    --runs) RUNS=${2:-5}; shift 2 ;;
    --rebuild) REBUILD=1; shift ;;
    -h|--help) sed -n "2,26p" "$0"; exit 0 ;;
    *) echo "bench-aarch64: неизвестный аргумент $1" >&2; exit 2 ;;
  esac
done

die() { echo "bench-aarch64: $*" >&2; exit 2; }
[ -x "$QEMU" ] || die "нет $QEMU (scripts/bootstrap.sh)"
[ -x "$OURS" ] || die "нет $OURS (make driver)"
[ -x "$GITBIN" ] || die "нет $GITBIN (scripts/bootstrap-sysroot-arm64.sh)"
case "$RUNS" in ""|*[!0-9]*) die "RUNS должен быть числом";; esac

mkdir -p "$WORK" "$TMPHOST" "$WORK/home" || die "не создать $WORK"

# Одно окружение на обе стороны: ни личных конфигов, ни системного gitconfig,
# ни локали, ни TZ — иначе git и наш бинарь платят за разное.
export LC_ALL=C TZ=UTC HOME=$WORK/home
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0
export GIT_AUTHOR_NAME=bench GIT_AUTHOR_EMAIL=bench@invalid
export GIT_COMMITTER_NAME=bench GIT_COMMITTER_EMAIL=bench@invalid
export GIT_AUTHOR_DATE="2023-11-15T01:15:00+0300"
export GIT_COMMITTER_DATE="2023-11-15T01:15:00+0300"

# --- время ----------------------------------------------------------------
now_us() {
  local t=${EPOCHREALTIME-}
  if [ -n "$t" ]; then
    t=${t/./}
    t=${t/,/}
    printf "%s" "$((10#$t))"
  else
    printf "%s" "$(( $(date +%s%N) / 1000 ))"
  fi
}

time_one() {  # $1..: команда; печатает микросекунды
  local t0 t1
  t0=$(now_us)
  "$@" >/dev/null 2>&1
  t1=$(now_us)
  printf "%s" "$(( t1 - t0 ))"
}

median() {  # медиана целых аргументов
  local n
  n=$(printf "%s\n" "$@" | wc -l)
  printf "%s\n" "$@" | sort -n | sed -n "$(( (n + 1) / 2 ))p"
}

# --- запуск обеих сторон --------------------------------------------------
CURFIX=""
CURFIX_OBJS=0
REPO=""
SHAS=""

run_ours_point() { "$QEMU" -L "$SYSROOT" "$OURS" -C "$REPO" "$@"; }
run_git_point()  { "$QEMU" -L "$SYSROOT" "$GITBIN" -C "$REPO" "$@"; }
run_ours_bulk()  { "$QEMU" -L "$SYSROOT" "$OURS" -C "$REPO" "$@" < "$SHAS"; }
run_git_bulk()   { "$QEMU" -L "$SYSROOT" "$GITBIN" -C "$REPO" "$@" < "$SHAS"; }

# --- одно измерение ------------------------------------------------------
# Меряет обе стороны на одной и той же команде и одном и том же stdin,
# сверяет вывод (столбец «вывод»: = совпал, ≠ нет, — наш не умеет) и пишет
# строку в $ROWS. Если наш бинарь команду не умеет — это ЧЕСТНО пишется в
# «примечание», а не выбрасывается: время git в такой строке остаётся.
meas() {
  local kind=$1 label=$2
  shift 2
  local oout=$TMPHOST/ours.out gout=$TMPHOST/git.out
  local rc=0 note="" match="=" i us o_us g_us
  local -a ot=() gt=()

  if [ "$kind" = bulk ]; then
    run_ours_bulk "$@" > "$oout" 2> "$TMPHOST/ours.err"; rc=$?
    run_git_bulk "$@" > "$gout" 2> "$TMPHOST/git.err"
  else
    run_ours_point "$@" > "$oout" 2> "$TMPHOST/ours.err"; rc=$?
    run_git_point "$@" > "$gout" 2> "$TMPHOST/git.err"
  fi

  if [ "$rc" -ne 0 ]; then
    note="наш не умеет (код $rc)"
  elif grep -qiE "usage:|unknown command|not supported" "$TMPHOST/ours.err" 2>/dev/null; then
    note="наш не умеет"
  fi
  if [ -n "$note" ]; then
    match="—"
  elif ! cmp -s "$oout" "$gout"; then
    match="≠"
  fi

  # Первый прогон каждой стороны — прогрев (страницы файлов фикстуры в кэше),
  # в медиану не идёт; дальше обе стороны чередуются прогон за прогоном.
  for ((i = 0; i < RUNS; i++)); do
    if [ -z "$note" ]; then
      if [ "$kind" = bulk ]; then us=$(time_one run_ours_bulk "$@"); else us=$(time_one run_ours_point "$@"); fi
      ot+=("$us")
    fi
    if [ "$kind" = bulk ]; then us=$(time_one run_git_bulk "$@"); else us=$(time_one run_git_point "$@"); fi
    gt+=("$us")
  done

  if [ -n "$note" ]; then o_us=""; else o_us=$(median "${ot[@]}"); fi
  g_us=$(median "${gt[@]}")
  printf "%s\t%s\t%s\t%s\t%s\t%s\t%s\n" \
    "$CURFIX" "$label" "$o_us" "$g_us" "$note" "$match" "$CURFIX_OBJS" >> "$ROWS"
}

# --- фикстуры ------------------------------------------------------------
make_loose() {
  local d=$1 i j f
  rm -rf "$d"
  git init -q -b main "$d" || return 1
  for ((i = 0; i < 40; i++)); do
    f=$d/f$i.txt
    : > "$f"
    for ((j = 0; j <= i; j++)); do printf "line %d\n" "$i" >> "$f"; done
  done
  git -C "$d" add -A || return 1
  git -C "$d" commit -qm c1 || return 1
}

make_big() {
  local d=$1
  rm -rf "$d"
  python3 - "$d" <<"BIG"
import os, random, subprocess, sys
dest = sys.argv[1]
random.seed(3)
def git(*a):
    subprocess.run(["git", "-C", dest] + list(a), check=True)
subprocess.run(["git", "init", "-q", "-b", "main", dest], check=True)
for c in range(30):
    d = os.path.join(dest, "d%d" % (c % 6))
    os.makedirs(d, exist_ok=True)
    for f in range(40):
        with open(os.path.join(d, "f%d.txt" % f), "a") as fh:
            fh.write(" ".join(str(random.randrange(10 ** 6)) for _ in range(120)) + "\n")
    git("add", "-A")
    git("commit", "-qm", "c%d" % c)
git("repack", "-adfq")
git("prune-packed")
BIG
}

# Репозиторий, который пишет НАШ мини-гит под qemu — реальный .git, но создан
# не git-ом: так проверяется, что обе стороны меряются и на его данных.
make_ours() {
  local d=$1 i f sha blob tree commit parent="" tlist=$TMPHOST/tree.list
  rm -rf "$d"
  mkdir -p "$d"
  "$QEMU" -L "$SYSROOT" "$OURS" init -q -b main "$d" || return 1
  for ((i = 1; i <= 10; i++)); do
    : > "$tlist"
    for f in a.txt b.txt c.txt; do
      printf "%s: строка %d\n" "$f" "$i" >> "$d/$f"
      sha=$(timeout 120 "$QEMU" -L "$SYSROOT" "$OURS" -C "$d" hash-object -w "$d/$f") || return 1
      printf "100644 blob %s\t%s\n" "$sha" "$f" >> "$tlist"
    done
    tree=$(timeout 120 "$QEMU" -L "$SYSROOT" "$OURS" -C "$d" mktree < "$tlist") || return 1
    if [ -n "$parent" ]; then
      commit=$(printf "c%d\n" "$i" | timeout 120 "$QEMU" -L "$SYSROOT" "$OURS" -C "$d" commit-tree "$tree" -p "$parent") || return 1
    else
      commit=$(printf "c%d\n" "$i" | timeout 120 "$QEMU" -L "$SYSROOT" "$OURS" -C "$d" commit-tree "$tree") || return 1
    fi
    timeout 120 "$QEMU" -L "$SYSROOT" "$OURS" -C "$d" update-ref refs/heads/main "$commit" || return 1
    parent=$commit
  done
}

make_fixtures() {
  mkdir -p "$FIX" || return 1
  if [ "$REBUILD" = 1 ] || [ ! -d "$FIX/packed/.git" ]; then
    echo "фикстура packed: клон $ROOT и repack -ad"
    rm -rf "$FIX/packed"
    git clone -q "$ROOT" "$FIX/packed" || return 1
    git -C "$FIX/packed" repack -adq || return 1
    git -C "$FIX/packed" prune-packed || return 1
  fi
  if [ "$REBUILD" = 1 ] || [ ! -d "$FIX/loose/.git" ]; then
    echo "фикстура loose: 40 файлов, один коммит, без паков"
    make_loose "$FIX/loose" || return 1
  fi
  if [ "$REBUILD" = 1 ] || [ ! -d "$FIX/big/.git" ]; then
    echo "фикстура big: 30 коммитов по 40 файлов, дельты"
    make_big "$FIX/big" || return 1
  fi
  if [ "$REBUILD" = 1 ] || [ ! -d "$FIX/ours/.git" ]; then
    echo "фикстура ours: репозиторий пишет наш мини-гит под qemu"
    make_ours "$FIX/ours" || return 1
  fi
}

# --- прогон по одной фикстуре --------------------------------------------
bench_fixture() {
  local name=$1 path=$2
  CURFIX=$name
  REPO=$path
  SHAS=$TMPHOST/shas.txt
  git -C "$REPO" cat-file --batch-all-objects --batch-check 2>/dev/null | cut -d" " -f1 > "$SHAS" ||
    die "$name: настоящий git не читает фикстуру"
  CURFIX_OBJS=$(wc -l < "$SHAS" | tr -d " ")
  echo "== $name: $CURFIX_OBJS объектов в $path"
  meas point "rev-parse HEAD" rev-parse HEAD
  meas point "rev-list --count HEAD" rev-list --count HEAD
  meas point "for-each-ref refname+objectname" for-each-ref "--format=%(refname) %(objectname)"
  meas point "for-each-ref %(objectname:short)" for-each-ref "--format=%(objectname:short)"
  meas point "cat-file -t HEAD" cat-file -t HEAD
  meas point "cat-file -s HEAD" cat-file -s HEAD
  meas point "cat-file -p HEAD" cat-file -p HEAD
  meas bulk "cat-file --batch-check (все)" cat-file --batch-check
  meas bulk "cat-file --batch (все тела)" cat-file --batch
}

# --- шапка, метаданные ---------------------------------------------------
echo "bench-aarch64: qemu $("$QEMU" --version | head -1)"
GITVER=$(timeout 120 "$QEMU" -L "$SYSROOT" "$GITBIN" --version 2>&1) || die "arm64-git не запускается"
echo "bench-aarch64: git  $GITVER ($GITBIN)"
echo "bench-aarch64: наш  $OURS ($(wc -c < "$OURS" | tr -d " ") байт, $(stat -c %y "$OURS"))"
echo "bench-aarch64: хост $(uname -m) $(uname -r), прогонов на медиану: $RUNS"

[ -f "$FIX/packed/.git/HEAD" ] || REBUILD=1
make_fixtures || die "фикстуры не создались"

# --- стоимость самого запуска под qemu (без работы по репозиторию) --------
# git динамический: под user-mode qemu его elf-загрузка и разбор символов
# стоят десятки миллисекунд, наш бинарь статический. Без этой линии таблица
# выше читалась бы неверно: часть «выигрыша» — это старт, а не работа.
start_ours() { "$QEMU" -L "$SYSROOT" "$OURS" >/dev/null 2>&1; }
start_git()  { "$QEMU" -L "$SYSROOT" "$GITBIN" --version >/dev/null 2>&1; }

startup_min() {  # $1 = функция запуска; минимум из RUNS прогонов
  local i us best=""
  "$1" >/dev/null 2>&1
  for ((i = 0; i < RUNS; i++)); do
    us=$(time_one "$1")
    if [ -z "$best" ] || [ "$us" -lt "$best" ]; then best=$us; fi
  done
  printf "%s" "$best"
}

# Старт меряется ТРИЖДЫ — до прогона по фикстурам, между ними и после, — и в
# оценку работы идёт МИНИМУМ: это пол стоимости запуска (шум и загрузка машины
# только добавляют), поэтому «работа = строка минус старт» перестаёт зависеть
# от того, что машина делала в момент измерения старта. Одного замера не
# хватало: старт git под qemu гулял 41..68 мс, и отношения работы от этого
# уезжали на десятки процентов.
STARTUP=$WORK/startup.tsv
STARTUP_RAW=$WORK/startup_raw.tsv
: > "$STARTUP_RAW"

startup_pass() {  # $1 = метка места замера; пишет строки в startup_raw.tsv
  local o g
  o=$(startup_min start_ours)
  g=$(startup_min start_git)
  printf "%s\tours\t%s\n" "$1" "$o" >> "$STARTUP_RAW"
  printf "%s\tgit\t%s\n" "$1" "$g" >> "$STARTUP_RAW"
}

min_of_side() {  # $1 = сторона; минимум по всем замерам
  awk -F"\t" -v side="$1"       '$2 == side { if (best == "" || $3 + 0 < best + 0) best = $3 } END { print best }'       "$STARTUP_RAW"
}

startup_pass start
: > "$ROWS"
bench_fixture packed "$FIX/packed"
startup_pass middle
bench_fixture loose "$FIX/loose"
bench_fixture big "$FIX/big"
startup_pass end
bench_fixture ours "$FIX/ours"

SU_OURS=$(min_of_side ours)
SU_GIT=$(min_of_side git)
printf "ours\t%s\n" "$SU_OURS" > "$STARTUP"
printf "git\t%s\n" "$SU_GIT" >> "$STARTUP"
echo "== старт под qemu (без работы, минимум из замеров): наш $((SU_OURS / 1000)) мс, git $((SU_GIT / 1000)) мс"

# --- метаданные и таблица ------------------------------------------------
# Отпечатки бинарей: minigit.c в основном проекте правят другие срезы, и
# числа имеют смысл только вместе с указанием, какой бинарь мерялся.
OUR_SHA=$(sha256sum "$OURS")
OUR_SHA=${OUR_SHA%% *}
GIT_SHA=$(sha256sum "$GITBIN")
GIT_SHA=${GIT_SHA%% *}
OUR_SIZE=$(wc -c < "$OURS" | tr -d " ")

{
  printf "qemu\t%s\n" "$("$QEMU" --version | head -1)"
  printf "git\t%s\n" "$GITVER"
  printf "our_binary\t%s\n" "$OURS"
  printf "runs\t%s\n" "$RUNS"
  printf "host\t%s %s\n" "$(uname -m)" "$(uname -r)"
  printf "git_binary\t%s\n" "$GITBIN"
  printf "sysroot\t%s\n" "$SYSROOT"
  # Отпечатки бинарей: minigit.c в основном проекте правится другими срезами,
  # и числа имеют смысл только с указанием, какой именно бинарь мерялся.
  printf "our_sha\t%s\n" "$OUR_SHA"
  printf "our_size\t%s\n" "$OUR_SIZE"
  printf "git_sha\t%s\n" "$GIT_SHA"
} > "$META"
python3 - "$ROWS" "$JSON" "$TABLE" "$META" "$STARTUP" <<"PY" || die "не собрать таблицу/JSON"
import datetime, json, os, sys

rows_path, json_path, table_path, meta_path, startup_path = sys.argv[1:6]

meta = {}
for line in open(meta_path, encoding="utf-8"):
    k, _, v = line.rstrip("\n").partition("\t")
    meta[k] = v

rows = []
for line in open(rows_path, encoding="utf-8"):
    line = line.rstrip("\n")
    if not line:
        continue
    fx, label, ours, gitv, note, match, objs = line.split("\t")
    rows.append({
        "fixture": fx,
        "command": label,
        "ours_us": int(ours) if ours else None,
        "git_us": int(gitv),
        "ratio": (int(ours) / int(gitv)) if ours else None,
        "note": note,
        "output": match,
        "objects": int(objs),
    })

order, by_fx = [], {}
for r in rows:
    if r["fixture"] not in by_fx:
        by_fx[r["fixture"]] = []
        order.append(r["fixture"])
    by_fx[r["fixture"]].append(r)

def ms(v):
    return "—" if v is None else "%.2f" % (v / 1000.0)

def ratio(v):
    return "—" if v is None else "%.2fx" % v

lines = [
    "| фикстура | команда | наш, мс | git, мс | наш/git | вывод | примечание |",
    "| --- | --- | ---: | ---: | ---: | :---: | --- |",
]
for fx in order:
    for r in by_fx[fx]:
        lines.append("| %s | %s | %s | %s | %s | %s | %s |" % (
            fx, r["command"], ms(r["ours_us"]), ms(r["git_us"]),
            ratio(r["ratio"]), r["output"], r["note"]))
table = "\n".join(lines) + "\n"

startup = {}
for line in open(startup_path, encoding="utf-8"):
    k, _, v = line.rstrip("\n").partition("\t")
    if k:
        startup[k] = int(v)
su_ours = startup.get("ours", 0)
su_git = startup.get("git", 0)
startup_table = "\n".join([
    "",
    "| что | мс |",
    "| --- | ---: |",
    "| старт под qemu: наш (без команды) | %s |" % (("%.2f" % (su_ours / 1000.0)) if su_ours else "—"),
    "| старт под qemu: git --version | %s |" % (("%.2f" % (su_git / 1000.0)) if su_git else "—"),
])

unsupported = [r for r in rows if r["note"]]
mismatch = [r for r in rows if r["output"] == "≠"]
summary = [
    "",
    "Сверок: %d, из них наш не умеет: %d, выводы разошлись: %d." % (
        len(rows), len(unsupported), len(mismatch)),
]

payload = {
    "generated": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "runs": int(meta.get("runs", 0) or 0),
    "qemu": meta.get("qemu", ""),
    "git_aarch64": meta.get("git", ""),
    "git_binary": meta.get("git_binary", ""),
    "sysroot": meta.get("sysroot", ""),
    "our_binary": meta.get("our_binary", ""),
    "our_binary_sha256": meta.get("our_sha", ""),
    "our_binary_bytes": int(meta.get("our_size", 0) or 0),
    "git_binary_sha256": meta.get("git_sha", ""),
    "host": meta.get("host", ""),
    "startup_ms": {
        "ours_no_command": (su_ours / 1000.0) if su_ours else None,
        "git_version": (su_git / 1000.0) if su_git else None,
    },
    "note": ("Обе стороны запущены одним qemu-aarch64 (user-mode) с одним -L "
             "sysroot на одних и тех же фикстурах; медиана из runs прогонов, "
             "время процесса целиком. Отношения осмысленны, абсолютные "
             "миллисекунды — нет: qemu замедляет обе стороны и не равен телефону."),
    "fixtures": [
        {
            "name": fx,
            "objects": by_fx[fx][0]["objects"],
            "rows": [
                {
                    "command": r["command"],
                    "ours_ms": (r["ours_us"] / 1000.0) if r["ours_us"] else None,
                    "git_ms": r["git_us"] / 1000.0,
                    "ratio": r["ratio"],
                    "output": r["output"],
                    "note": r["note"],
                }
                for r in by_fx[fx]
            ],
        }
        for fx in order
    ],
}

with open(json_path, "w", encoding="utf-8") as fh:
    json.dump(payload, fh, ensure_ascii=False, indent=1)
    fh.write("\n")
with open(table_path, "w", encoding="utf-8") as fh:
    fh.write(table)
    fh.write(startup_table + "\n")
    fh.write("\n".join(summary) + "\n")

print("")
print(table)
print(startup_table)
print(" ".join(summary))
PY

echo ""
echo "bench-aarch64: таблица  -> $TABLE"
echo "bench-aarch64: JSON      -> $JSON"
echo "bench-aarch64: строки    -> $ROWS"
echo "bench-aarch64: оговорка — qemu замедляет ОБЕ стороны; сами по себе"
echo "               миллисекунды не переносимы, сравнимы только отношения."
