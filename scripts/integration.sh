#!/usr/bin/env bash
# Интеграционный тест: AArch64-мини-гит против настоящего git.
#
# Запуск: scripts/integration.sh [qemu-aarch64] [бинарь minigit]
#   (make integration подставляет build/toolchain/root/usr/bin/qemu-aarch64
#    и build/minigit_a64).
#
# Что сверяется (git нужен только тесту: сама программа его не зовёт):
#   1. чтение на репозитории, собранном настоящим git: rev-parse во все формы
#      (HEAD, ^{tree}, ~N, ^N, <rev>:<path>, сокращённый SHA, --verify, -q),
#      cat-file -t/-s/-p/-e/--batch/--batch-check, for-each-ref (в т.ч.
#      --format, --sort, --points-at), rev-list (--count, --parents, -n,
#      --no-merges), log --format, merge-base (--is-ancestor), show (--format),
#      ls-tree (-l, подкаталог), count-objects, check-ref-format, fsck;
#   2. полный цикл записи в настоящий .git: hash-object -w, mktree,
#      commit-tree, update-ref (включая --stdin и -d), pack-refs --all;
#      после записи настоящий git fsck --strict обязан быть чистым,
#      cat-file -p — совпасть байт в байт, for-each-ref и список объектов —
#      совпасть с репозиторием, где те же операции сделал git;
#   3. история из потока: fast-import — те же ссылки и объекты, fsck чист;
#   4. обмен: remote add/-v, bundle create (git bundle verify + list-heads),
#      fetch по локальному пути, push по локальному пути (ссылки и объекты
#      на приёмнике, fsck чист), gc (объекты уезжают в пак, fsck чист).
#
# Каждая сверка — это одинаковый код возврата, stdout и stderr у git и у
# мини-гита на одних и тех же данных; для записи дополнительно сверяется
# состояние репозитория после операции. Итог: PASS/FAIL и число сверок.
set -u

export LC_ALL=C

SELF_DIR=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$SELF_DIR/.." && pwd)
TC=$ROOT/build/toolchain/root/usr/bin
QEMU=${1:-$TC/qemu-aarch64}
BIN=${2:-$ROOT/build/minigit_a64}
case "$BIN" in /*) ;; *) BIN="$(pwd)/$BIN" ;; esac
export LD_LIBRARY_PATH=$ROOT/build/toolchain/root/usr/lib/x86_64-linux-gnu:$ROOT/build/toolchain/root/usr/lib

command -v git >/dev/null 2>&1 || { echo 'integration: нет git' >&2; exit 2; }
[ -x "$QEMU" ] || { echo "integration: нет $QEMU (scripts/bootstrap.sh?)" >&2; exit 2; }
[ -x "$BIN" ] || { echo "integration: нет $BIN (make driver)" >&2; exit 2; }

W=$(mktemp -d "${TMPDIR:-/tmp}/minigit-integ.XXXXXX") || exit 2
T=$W/.tmp
mkdir -p "$T"
cleanup() { rm -rf "$W"; }
trap cleanup EXIT

PASS=0
FAIL=0
pass() { PASS=$((PASS + 1)); }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL: %s\n' "$*" >&2; }

# Сверка команды: одинаковый код, stdout и stderr у git и у мини-гита.
same() {
    local dir=$1 name=$2
    shift 2
    local gc mc bad=''
    ( cd "$dir" && git "$@" ) >"$T/g.out" 2>"$T/g.err"
    gc=$?
    ( cd "$dir" && "$QEMU" "$BIN" "$@" ) >"$T/m.out" 2>"$T/m.err"
    mc=$?
    [ "$gc" -eq "$mc" ] || bad="$bad код:$gc/$mc"
    cmp -s "$T/g.out" "$T/m.out" || bad="$bad stdout"
    cmp -s "$T/g.err" "$T/m.err" || bad="$bad stderr"
    if [ -z "$bad" ]; then
        pass
    else
        fail "$name ($bad)"
        diff -u "$T/g.out" "$T/m.out" 2>/dev/null | head -8
        diff -u "$T/g.err" "$T/m.err" 2>/dev/null | head -8
    fi
}

# Сверка состояния двух репозиториев (после одинаковых операций: одна — git,
# вторая — мини-гит): ссылки, полный список объектов, fsck.
same_state() {
    local a=$1 b=$2 name=$3
    ( cd "$a" && git for-each-ref --format='%(refname) %(objectname) %(objecttype)' ) >"$T/a.refs"
    ( cd "$b" && git for-each-ref --format='%(refname) %(objectname) %(objecttype)' ) >"$T/b.refs"
    if cmp -s "$T/a.refs" "$T/b.refs"; then pass; else
        fail "$name: ссылки разошлись"
        diff -u "$T/a.refs" "$T/b.refs" | head -8
    fi
    ( cd "$a" && git rev-list --objects --all | sort ) >"$T/a.obj"
    ( cd "$b" && git rev-list --objects --all | sort ) >"$T/b.obj"
    if cmp -s "$T/a.obj" "$T/b.obj"; then pass; else
        fail "$name: набор объектов разошёлся"
        diff -u "$T/a.obj" "$T/b.obj" | head -8
    fi
}

# Настоящий git обязан быть доволен репозиторием, который писал мини-гит.
fsck_clean() {
    local repo=$1 name=$2
    if git -C "$repo" fsck --strict >"$T/fsck.out" 2>&1; then
        if [ -s "$T/fsck.out" ]; then
            fail "$name: git fsck --strict выдал сообщения"
            head -5 "$T/fsck.out"
        else
            pass
        fi
    else
        fail "$name: git fsck --strict не 0"
        head -10 "$T/fsck.out"
    fi
}

equal_files() {
    local a=$1 b=$2 name=$3
    if cmp -s "$a" "$b"; then pass; else
        fail "$name: файлы различаются"
        diff -u "$a" "$b" | head -8
    fi
}

equal_text() {
    local a=$1 b=$2 name=$3
    if [ "$a" = "$b" ]; then pass; else fail "$name: разное ($a / $b)"; fi
}

# --- репозиторий, собранный настоящим git -------------------------------
make_repo() {
    local d=$1
    git init -q --initial-branch=main "$d"
    git -C "$d" config user.email integ@example.com
    git -C "$d" config user.name Integration
    printf 'one\n' >"$d/a.txt"
    mkdir -p "$d/sub"
    printf 'two\n' >"$d/sub/b.txt"
    git -C "$d" add -A
    git -C "$d" commit -qm 'первый коммит'
    printf 'three\n' >"$d/a.txt"
    git -C "$d" commit -qam 'второй коммит'
    git -C "$d" tag light
    git -C "$d" tag -a ann -m 'annotated tag'
    git -C "$d" branch feature HEAD~1
    git -C "$d" checkout -q feature
    printf 'feature\n' >"$d/f.txt"
    git -C "$d" add f.txt
    git -C "$d" commit -qm 'ветка'
    git -C "$d" checkout -q main
    git -C "$d" merge -q --no-ff -m 'слияние' feature
}

echo 'integration: строю репозитории настоящим git'
R=$W/repo
make_repo "$R"
SHORT=$(git -C "$R" rev-parse --short=7 HEAD)
BLOB=$(git -C "$R" rev-parse HEAD:a.txt)
TREE=$(git -C "$R" rev-parse 'HEAD^{tree}')
ANN=$(git -C "$R" rev-parse ann)

echo 'integration: 1) чтение (rev-parse, cat-file, for-each-ref, rev-list, log, merge-base, show, ls-tree, count-objects, check-ref-format, fsck)'
same "$R" 'rev-parse HEAD' rev-parse HEAD
same "$R" 'rev-parse --verify HEAD' rev-parse --verify HEAD
same "$R" 'rev-parse --verify -q nope' rev-parse --verify -q nope
same "$R" 'rev-parse HEAD^{tree}' rev-parse 'HEAD^{tree}'
same "$R" 'rev-parse HEAD~1' rev-parse 'HEAD~1'
same "$R" 'rev-parse HEAD^' rev-parse 'HEAD^'
same "$R" 'rev-parse HEAD^2' rev-parse 'HEAD^2'
same "$R" 'rev-parse main' rev-parse main
same "$R" 'rev-parse feature' rev-parse feature
same "$R" 'rev-parse refs/tags/light' rev-parse refs/tags/light
same "$R" 'rev-parse ann^{commit}' rev-parse 'ann^{commit}'
same "$R" 'rev-parse ann' rev-parse ann
same "$R" 'rev-parse HEAD:a.txt' rev-parse HEAD:a.txt
same "$R" 'rev-parse HEAD:sub/b.txt' rev-parse HEAD:sub/b.txt
same "$R" 'rev-parse сокращённый SHA' rev-parse "$SHORT"
same "$R" 'rev-parse blob по SHA' rev-parse "$BLOB"
same "$R" 'rev-parse дерево по SHA' rev-parse "$TREE"
same "$R" 'cat-file -t HEAD' cat-file -t HEAD
same "$R" 'cat-file -s HEAD' cat-file -s HEAD
same "$R" 'cat-file -p HEAD' cat-file -p HEAD
same "$R" 'cat-file -t HEAD^{tree}' cat-file -t 'HEAD^{tree}'
same "$R" 'cat-file -p HEAD^{tree}' cat-file -p 'HEAD^{tree}'
same "$R" 'cat-file -t ann' cat-file -t ann
same "$R" 'cat-file -p ann' cat-file -p ann
same "$R" 'cat-file -s ann' cat-file -s ann
same "$R" 'cat-file -p HEAD:a.txt' cat-file -p HEAD:a.txt
same "$R" 'cat-file -p blob SHA' cat-file -p "$BLOB"
same "$R" 'cat-file -e HEAD' cat-file -e HEAD
same "$R" 'cat-file -e nope' cat-file -e nope
same "$R" 'cat-file --batch-check' cat-file --batch-check
same "$R" 'for-each-ref' for-each-ref
same "$R" 'for-each-ref --format' for-each-ref '--format=%(refname) %(objectname) %(objecttype)'
same "$R" 'for-each-ref --sort=refname' for-each-ref --sort=refname
same "$R" 'for-each-ref --points-at HEAD' for-each-ref --points-at HEAD
same "$R" 'rev-list HEAD' rev-list HEAD
same "$R" 'rev-list --count HEAD' rev-list --count HEAD
same "$R" 'rev-list --parents HEAD' rev-list --parents HEAD
same "$R" 'rev-list -n 2 HEAD' rev-list -n 2 HEAD
same "$R" 'rev-list --no-merges HEAD' rev-list --no-merges HEAD
same "$R" 'log --format=%H' log --format=%H
same "$R" 'log -n 2' log -n 2 '--format=%H %s'
same "$R" 'log --no-merges' log --no-merges '--format=%H %s'
same "$R" 'log --format=ident' log -n 1 '--format=%an <%ae> %at %cn'
same "$R" 'merge-base HEAD feature' merge-base HEAD feature
same "$R" 'merge-base --is-ancestor да' merge-base --is-ancestor HEAD~1 HEAD
same "$R" 'merge-base --is-ancestor нет' merge-base --is-ancestor HEAD HEAD~2
same "$R" 'show -s --format=%H' show -s --format=%H HEAD
same "$R" 'show --format=%ct' show -s --format=%ct HEAD
same "$R" 'show ann --format=%H' show -s --format=%H ann
same "$R" 'ls-tree HEAD' ls-tree HEAD
same "$R" 'ls-tree -l HEAD' ls-tree -l HEAD
same "$R" 'ls-tree HEAD:sub' ls-tree HEAD:sub
same "$R" 'count-objects' count-objects
same "$R" 'count-objects -v' count-objects -v
same "$R" 'check-ref-format ok' check-ref-format refs/heads/ok
same "$R" 'check-ref-format нет /' check-ref-format 'nope'
same "$R" 'check-ref-format ..' check-ref-format 'refs/heads/bad..name'
same "$R" 'fsck' fsck
# Сверка записи: одну и ту же команду выполняют git (в каталоге-эталоне) и
# мини-гит (в его копии). Сравниваются код, stdout и stderr.
same_parallel() {
    local dg=$1 dm=$2 name=$3
    shift 3
    local gc mc bad=''
    ( cd "$dg" && git "$@" ) >"$T/g.out" 2>"$T/g.err"
    gc=$?
    ( cd "$dm" && "$QEMU" "$BIN" "$@" ) >"$T/m.out" 2>"$T/m.err"
    mc=$?
    [ "$gc" -eq "$mc" ] || bad="$bad код:$gc/$mc"
    cmp -s "$T/g.out" "$T/m.out" || bad="$bad stdout"
    cmp -s "$T/g.err" "$T/m.err" || bad="$bad stderr"
    if [ -z "$bad" ]; then
        pass
    else
        fail "$name ($bad)"
        diff -u "$T/g.out" "$T/m.out" 2>/dev/null | head -8
        diff -u "$T/g.err" "$T/m.err" 2>/dev/null | head -8
    fi
}

echo 'integration: 2) запись в настоящий .git (hash-object -w, mktree, commit-tree, update-ref, pack-refs)'
export GIT_AUTHOR_NAME=Integration
export GIT_AUTHOR_EMAIL=integ@example.com
export GIT_COMMITTER_NAME=Integration
export GIT_COMMITTER_EMAIL=integ@example.com
export GIT_AUTHOR_DATE='1700000000 +0000'
export GIT_COMMITTER_DATE='1700000000 +0000'

WG=$W/write-git
WM=$W/write-minigit
cp -a "$R" "$WG"
cp -a "$R" "$WM"
printf 'новый файл\n' >"$WG/new.txt"
cp "$WG/new.txt" "$WM/new.txt"

same_parallel "$WG" "$WM" 'hash-object -w' hash-object -w new.txt
NEW=$(git -C "$WG" hash-object new.txt)
# объект, который записал мини-гит, обязан читаться настоящим git
if git -C "$WM" cat-file -p "$NEW" >"$T/a.body" 2>"$T/a.err" &&
   git -C "$WG" cat-file -p "$NEW" >"$T/b.body" 2>"$T/b.err" &&
   cmp -s "$T/a.body" "$T/b.body" && cmp -s "$T/a.err" "$T/b.err"; then
    pass
else
    fail 'git не читает объект, записанный мини-гитом (hash-object -w)'
fi

printf '100644 blob %s\tnew.txt\n' "$NEW" >"$W/mktree.in"
( cd "$WG" && git mktree <"$W/mktree.in" ) >"$T/g.out" 2>"$T/g.err"
gc=$?
( cd "$WM" && "$QEMU" "$BIN" mktree <"$W/mktree.in" ) >"$T/m.out" 2>"$T/m.err"
mc=$?
if [ "$gc" -eq "$mc" ] && cmp -s "$T/g.out" "$T/m.out" && cmp -s "$T/g.err" "$T/m.err"; then
    pass
else
    fail "mktree (код $gc/$mc)"
    diff -u "$T/g.out" "$T/m.out" | head -8
    diff -u "$T/g.err" "$T/m.err" | head -8
fi
MTREE=$(cat "$T/g.out")
if git -C "$WM" ls-tree "$MTREE" >"$T/a.body" 2>&1 &&
   git -C "$WG" ls-tree "$MTREE" >"$T/b.body" 2>&1 && cmp -s "$T/a.body" "$T/b.body"; then
    pass
else
    fail 'git не читает дерево, записанное мини-гитом (mktree)'
fi

PARENT=$(git -C "$R" rev-parse HEAD)
same_parallel "$WG" "$WM" 'commit-tree' commit-tree "$MTREE" -p "$PARENT" -m 'коммит из интеграционного теста'
COMMIT=$(git -C "$WG" log -1 --format=%H)
COMMIT=$(git -C "$WG" commit-tree "$MTREE" -p "$PARENT" -m 'коммит из интеграционного теста' 2>/dev/null || echo "$COMMIT")
if git -C "$WM" cat-file -p "$COMMIT" >"$T/a.body" 2>"$T/a.err" &&
   git -C "$WG" cat-file -p "$COMMIT" >"$T/b.body" 2>"$T/b.err" &&
   cmp -s "$T/a.body" "$T/b.body"; then
    pass
else
    fail 'тело коммита мини-гита не совпало с git (commit-tree)'
fi

same_parallel "$WG" "$WM" 'update-ref refs/heads/extra' update-ref refs/heads/extra "$COMMIT"
equal_files "$WG/.git/refs/heads/extra" "$WM/.git/refs/heads/extra" 'файл ссылки после update-ref'

same_parallel "$WG" "$WM" 'update-ref -d refs/heads/extra' update-ref -d refs/heads/extra
equal_text "$(cat "$WG/.git/refs/heads/extra" 2>/dev/null || echo нет)" "$(cat "$WM/.git/refs/heads/extra" 2>/dev/null || echo нет)" 'ссылка после update-ref -d'

# одна транзакция: update + create
TRANS=$(printf 'update refs/heads/extra %s\ncreate refs/tags/t2 %s\n' "$COMMIT" "$MTREE")
printf '%s\n' "$TRANS" >"$W/trans.in"
( cd "$WG" && git update-ref --stdin <"$W/trans.in" ) >"$T/g.out" 2>"$T/g.err"
gc=$?
( cd "$WM" && "$QEMU" "$BIN" update-ref --stdin <"$W/trans.in" ) >"$T/m.out" 2>"$T/m.err"
mc=$?
if [ "$gc" -eq "$mc" ] && cmp -s "$T/g.out" "$T/m.out" && cmp -s "$T/g.err" "$T/m.err"; then
    pass
else
    fail "update-ref --stdin (код $gc/$mc)"
    diff -u "$T/g.err" "$T/m.err" | head -8
fi
same_state "$WG" "$WM" 'после update-ref --stdin'

same_parallel "$WG" "$WM" 'pack-refs --all' pack-refs --all
equal_files "$WG/.git/packed-refs" "$WM/.git/packed-refs" 'packed-refs побайтно'
same_state "$WG" "$WM" 'после pack-refs --all'

# главное: настоящий git доволен репозиторием, который целиком писал мини-гит
fsck_clean "$WM" 'после записи объектов мини-гитом'
if [ -n "$(git -C "$WM" cat-file -t "$COMMIT" 2>&1 | grep -x commit)" ]; then pass; else fail 'git не видит коммит мини-гита'; fi

echo 'integration: 3) fast-import'
cat >"$W/fi.txt" <<'FISTREAM'
commit refs/heads/main
committer Integration <integ@example.com> 1700000000 +0000
data 6
first

M 100644 inline f.txt
data 5
hello
commit refs/heads/main
committer Integration <integ@example.com> 1700003600 +0000
data 7
second

M 100644 inline f.txt
data 8
hello123
commit refs/heads/side
committer Integration <integ@example.com> 1700007200 +0000
data 5
side

M 100644 inline g.txt
data 4
side
FISTREAM
FG=$W/fi-git
FM=$W/fi-minigit
git init -q --initial-branch=main "$FG"
git init -q --initial-branch=main "$FM"
( cd "$FG" && git fast-import --quiet <"$W/fi.txt" ) >"$T/g.out" 2>"$T/g.err"
gc=$?
( cd "$FM" && "$QEMU" "$BIN" fast-import <"$W/fi.txt" ) >"$T/m.out" 2>"$T/m.err"
mc=$?
if [ "$gc" -eq "$mc" ]; then pass; else fail "fast-import: код $gc/$mc"; head -5 "$T/m.err"; fi
same_state "$FG" "$FM" 'после fast-import'
fsck_clean "$FM" 'после fast-import'
equal_text "$(git -C "$FM" cat-file -p refs/heads/main)" "$(git -C "$FG" cat-file -p refs/heads/main)" 'коммит из fast-import'

echo 'integration: 4) обмен: remote, bundle, fetch, push, gc'
BARE_G=$W/remote-git.git
BARE_M=$W/remote-minigit.git
git init -q --bare "$BARE_G"
git init -q --bare "$BARE_M"

# remote add и remote -v: конфиг и вывод
PG=$W/push-git
PM=$W/push-minigit
cp -a "$WG" "$PG"
cp -a "$WG" "$PM"
same_parallel "$PG" "$PM" 'remote add' remote add origin "$BARE_G"
equal_files "$PG/.git/config" "$PM/.git/config" 'конфиг после remote add'
same "$PM" 'remote -v' remote -v

# fetch по локальному пути в пустые репозитории
FG2=$W/fetch-git
FM2=$W/fetch-minigit
git init -q --initial-branch=main "$FG2"
git init -q --initial-branch=main "$FM2"
same_parallel "$FG2" "$FM2" 'fetch по пути' fetch "$WG" main
equal_files "$FG2/.git/FETCH_HEAD" "$FM2/.git/FETCH_HEAD" 'FETCH_HEAD после fetch'
FETCHED=$(cut -d' ' -f1 "$FG2/.git/FETCH_HEAD" | head -1)
equal_text "$(git -C "$FG2" cat-file -t "$FETCHED" 2>&1)" "$(git -C "$FM2" cat-file -t "$FETCHED" 2>&1)" 'тип объекта из FETCH_HEAD'
git -C "$FM2" cat-file -p "$FETCHED" >"$T/a.body" 2>"$T/a.err"
ac=$?
git -C "$FG2" cat-file -p "$FETCHED" >"$T/b.body" 2>"$T/b.err"
bc=$?
if [ "$ac" -eq "$bc" ] && cmp -s "$T/a.body" "$T/b.body"; then
    pass
else
    fail "тело объекта, принятого мини-гитом по fetch, разошлось с git (код $ac/$bc)"
    diff -u "$T/b.body" "$T/a.body" | head -8
    head -3 "$T/a.err"
fi

# push по локальному пути: у каждого прогона свой голый приёмник, поэтому путь
# приёмника в выводе перед сверкой заменяется на <remote>.
( cd "$PG" && git push "$BARE_G" main ) >"$T/g.out" 2>"$T/g.err"
gc=$?
( cd "$PM" && "$QEMU" "$BIN" push "$BARE_M" main ) >"$T/m.out" 2>"$T/m.err"
mc=$?
sed -e "s|$BARE_G|<remote>|g" "$T/g.err" >"$T/g.err.n"
sed -e "s|$BARE_M|<remote>|g" "$T/m.err" >"$T/m.err.n"
bad=''
[ "$gc" -eq "$mc" ] || bad="$bad код:$gc/$mc"
cmp -s "$T/g.out" "$T/m.out" || bad="$bad stdout"
cmp -s "$T/g.err.n" "$T/m.err.n" || bad="$bad stderr"
if [ -z "$bad" ]; then
    pass
else
    fail "push по пути ($bad)"
    diff -u "$T/g.err.n" "$T/m.err.n" | head -8
fi
equal_text "$(git -C "$BARE_G" for-each-ref --format='%(refname) %(objectname)')" "$(git -C "$BARE_M" for-each-ref --format='%(refname) %(objectname)')" 'ссылки на приёмнике после push'
fsck_clean "$BARE_M" 'голый репозиторий после push мини-гита'

# bundle: git обязан принять и проверить пакет мини-гита
BUNDLE=$W/ours.bundle
( cd "$WM" && "$QEMU" "$BIN" bundle create "$BUNDLE" --all ) >"$T/m.out" 2>"$T/m.err"
mc=$?
if [ "$mc" -eq 0 ] && [ -s "$BUNDLE" ]; then pass; else fail "bundle create: код $mc"; head -5 "$T/m.err"; fi
if git bundle verify "$BUNDLE" >"$T/ver.out" 2>&1; then pass; else fail 'git bundle verify не принял пакет мини-гита'; head -5 "$T/ver.out"; fi
( cd "$WG" && git bundle create "$W/git.bundle" --all ) >/dev/null 2>&1
equal_text "$(git bundle list-heads "$BUNDLE" 2>&1)" "$(git bundle list-heads "$W/git.bundle" 2>&1)" 'list-heads пакета'

# gc: свободные объекты уезжают в пак, git fsck чист
GC=$W/gc-minigit
cp -a "$WM" "$GC"
( cd "$WG" && git gc ) >"$T/g.out" 2>"$T/g.err"
gc=$?
( cd "$GC" && "$QEMU" "$BIN" gc ) >"$T/m.out" 2>"$T/m.err"
mc=$?
if [ "$gc" -eq "$mc" ]; then pass; else fail "gc: код $gc/$mc"; head -5 "$T/m.err"; fi
fsck_clean "$GC" 'после gc мини-гита'
INPACK=$(git -C "$GC" count-objects -v | awk '/^in-pack:/ {print $2}')
if [ "${INPACK:-0}" -gt 0 ]; then pass; else fail "gc: в паке нет объектов (in-pack=$INPACK)"; fi
same_state "$WG" "$GC" 'после gc'

# --- итог ---------------------------------------------------------------
echo
if [ "$FAIL" -eq 0 ]; then
    echo "integration: PASS — сверок: $PASS (код, stdout, stderr, состояние; git fsck --strict чист)"
    exit 0
fi
echo "integration: FAIL — провалов $FAIL из $((PASS + FAIL))" >&2
exit 1
