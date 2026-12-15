#!/bin/bash
# Реальный стенд на устройстве: наш minigit_android против НАСТОЯЩЕГО git 2.53.0,
# собранного под Android (scripts/build-git-android.sh) и лежащего на телефоне.
#
#   scripts/git-device-stand.sh            — прогнать стенд на подключённом телефоне
#   ADB=... SERIAL=... scripts/git-device-stand.sh
#
# Что делает:
#   1) кладёт на устройство настоящий git (build/git-android/git + шаблоны + ссылки
#      git-receive-pack/git-upload-pack/git-upload-archive) и наш build/minigit_android;
#   2) на САМОМ устройстве собирает фикстуры НАСТОЯЩИМ git (рыхлую и упакованную —
#      после git gc), гоняет на них пары команд: git и наш мини-гит с одинаковыми
#      аргументами и окружением, сверяет код выхода, stdout, stderr байт в байт, а
#      также состояние репозитория (for-each-ref, fsck --strict, список файлов .git),
#      которое считает НАСТОЯЩИЙ git в обоих репозиториях;
#   3) «наш читает git-ово» — пары идут по репозиториям, созданным git (в том числе
#      упакованным); «git читает наше» — близнецы twin: одинаковые репозитории
#      строятся git-ом и мини-гитом, потом НАСТОЯЩИЙ git читает оба;
#   4) крест-накрест по bundle: git проверяет бандл мини-гита, мини-гит — бандл git;
#   5) сверяет SHA, которые считает git на устройстве, с тем, что считает git на
#      хосте по тому же детерминированному рецепту.
#
# Замеров производительности здесь нет (решение владельца 2026-12-15): телефон —
# стенд корректности. Вывод — в файлы, на экран итог.
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
ADB=${ADB:-${ANDROID_HOME:-$HOME/Android/Sdk}/platform-tools/adb}
[ -x "$ADB" ] || ADB=$(command -v adb || true)
[ -n "$ADB" ] || {
    echo "git-device-stand: adb не найден (задайте ADB=...)" >&2; exit 2
}
SERIAL=${SERIAL:-}
GITBIN=$ROOT/build/git-android/git
TEMPL=$ROOT/build/git-android/templates
MINIBIN=$ROOT/build/minigit_android
DEV=/data/local/tmp/minigit-aarch64
WORK=$DEV/stand
OUT=$ROOT/build/git-device-stand
export LC_ALL=C

[ -f "$GITBIN" ] || {
    echo "git-device-stand: нет $GITBIN (scripts/build-git-android.sh)" >&2; exit 2
}
[ -d "$TEMPL" ] || {
    echo "git-device-stand: нет $TEMPL (scripts/build-git-android.sh)" >&2; exit 2
}
[ -f "$MINIBIN" ] || {
    echo "git-device-stand: нет $MINIBIN (scripts/android-build.sh)" >&2; exit 2
}

if [ -z "$SERIAL" ]; then
    SERIAL=$("$ADB" devices 2>/dev/null | awk 'NR>1 && $2=="device" {print $1; exit}')
fi
[ -n "$SERIAL" ] || {
    echo "git-device-stand: нет устройства (adb devices)" >&2
    "$ADB" devices -l; exit 3
}

dsh() { timeout 300 "$ADB" -s "$SERIAL" shell "$*" 2>&1 | tr -d '\r'; }
dpush() { timeout 180 "$ADB" -s "$SERIAL" push "$1" "$2" >/dev/null 2>&1; }

echo "git-device-stand: adb $ADB, устройство $SERIAL"
for p in ro.product.model ro.build.version.release ro.product.cpu.abi; do
    echo "  $p: $(timeout 20 "$ADB" -s "$SERIAL" shell getprop "$p" 2>/dev/null | tr -d '\r')"
done

rm -rf "$OUT"
mkdir -p "$OUT" || exit 2

# --- 1. установка на устройство --------------------------------------------
dsh "rm -rf $DEV/git $DEV/minigit && mkdir -p $DEV/git/bin $DEV/git/home $DEV/git/tmp" >/dev/null
dpush "$GITBIN" "$DEV/git/bin/git" || {
    echo "git-device-stand: push git не удался" >&2; exit 4
}
dpush "$TEMPL" "$DEV/git/templates" || {
    echo "git-device-stand: push шаблонов не удался" >&2; exit 4
}
dpush "$MINIBIN" "$DEV/minigit" || {
    echo "git-device-stand: push minigit не удался" >&2; exit 4
}
# Поштучные builtins (git-receive-pack/git-upload-pack/git-upload-archive) нужны
# локальному транспорту: git зовёт их как отдельные программы (симлинк на себя же —
# они встроены в бинарь). Без них push/fetch по локальному пути не работают.
dsh "cd $DEV/git/bin && chmod 755 git && ln -sf git git-receive-pack && ln -sf git git-upload-pack && ln -sf git git-upload-archive && chmod 755 $DEV/minigit" >/dev/null

echo "git-device-stand: git --version на устройстве:"
GV=$(dsh "$DEV/git/bin/git --version")
echo "  $GV"
printf '%s\n' "$GV" >"$OUT/git-version.txt"

# --- 2. сценарий для устройства ---------------------------------------------
cat >"$OUT/device-stand.sh" <<'DEVICE'
#!/system/bin/sh
# Стенд на САМОМ устройстве: НАСТОЯЩИЙ git 2.53.0 против minigit_android.
# $1 — каталог мини-гита на устройстве (git/bin/git, minigit, git/templates).
# Скрипт только запускает команды и раскладывает результаты по файлам в out/;
# сравнение делает хост-скрипт (scripts/git-device-stand.sh).
set -u
BASE=${1:-/data/local/tmp/minigit-aarch64}
GIT=$BASE/git/bin/git
MG=$BASE/minigit
WORK=$BASE/stand
OUT=$WORK/out

export HOME="$BASE/git/home" GIT_CONFIG_GLOBAL="$BASE/git/home/.gitconfig"
export GIT_TEMPLATE_DIR="$BASE/git/templates" TMPDIR="$BASE/git/tmp"
export GIT_CONFIG_NOSYSTEM=1 LC_ALL=C TZ=UTC
export PATH="$BASE/git/bin:/system/bin:/system/xbin"
export GIT_AUTHOR_NAME='A U Thor' GIT_AUTHOR_EMAIL='author@example.invalid'
export GIT_COMMITTER_NAME='C O Mitter' GIT_COMMITTER_EMAIL='committer@example.invalid'
# Даты фиксированы НА ВСЁ: иначе commit-tree (и любой коммит) берёт текущую
# секунду, SHA у git и мини-гита расходятся, и сверка флейкует (поймано на
# w-commit-tree: оба прогона в разных секундах — разные SHA). В фикстуре даты
# задаются поштучно и перекрывают эти.
export GIT_AUTHOR_DATE='1700000000 +0000' GIT_COMMITTER_DATE='1700000000 +0000'

rm -rf "$WORK" || exit 3
mkdir -p "$WORK" "$OUT" "$HOME" "$TMPDIR" || exit 3
"$GIT" config --global user.name 'C O Mitter' || exit 3
"$GIT" config --global user.email 'committer@example.invalid' || exit 3
"$GIT" config --global init.defaultBranch main || exit 3
: >"$OUT/manifest"

# --- фикстура: одна и та же история, детерминированная (даты, имена, почты) ---
# Тот же рецепт собирается на хосте настоящим git — SHA обязаны совпасть.
gen_fixture() { # gen_fixture <каталог>
    rm -rf "$1"
    "$GIT" init -q "$1" || exit 1
    (
        cd "$1" || exit 1
        mkdir -p sub/deep
        printf 'one\n' > a.txt
        printf 'inner\n' > sub/inner.txt
        printf 'deep\n' > sub/deep/x.txt
        : > empty.txt
        GIT_AUTHOR_DATE='1700000000 +0000' GIT_COMMITTER_DATE='1700000000 +0000' "$GIT" add -A
        GIT_AUTHOR_DATE='1700000000 +0000' GIT_COMMITTER_DATE='1700000000 +0000' "$GIT" commit -qm 'first commit' || exit 1
        printf 'two\n' > b.txt
        printf '#!/bin/sh\necho hi\n' > run.sh
        chmod 755 run.sh
        "$GIT" add -A
        GIT_AUTHOR_DATE='1700100000 +0000' GIT_COMMITTER_DATE='1700100000 +0000' "$GIT" commit -qm 'second commit' || exit 1
        "$GIT" tag v1
        GIT_COMMITTER_DATE='1700100000 +0000' "$GIT" tag -a -m 'tag of second' atag
        printf 'three\n' > c.txt
        ln -s a.txt link.txt
        "$GIT" add -A
        GIT_AUTHOR_DATE='1700200000 +0000' GIT_COMMITTER_DATE='1700200000 +0000' "$GIT" commit -qm 'third commit' || exit 1
        "$GIT" checkout -q -b side HEAD~2 || exit 1
        printf 'side\n' > s.txt
        "$GIT" add -A
        GIT_AUTHOR_DATE='1700300000 +0000' GIT_COMMITTER_DATE='1700300000 +0000' "$GIT" commit -qm 'side commit' || exit 1
        "$GIT" checkout -q main || exit 1
        GIT_AUTHOR_DATE='1700400000 +0000' GIT_COMMITTER_DATE='1700400000 +0000' "$GIT" merge -q --no-ff -m 'merge side' side || exit 1
        "$GIT" update-ref refs/signals/todo__1 "$("$GIT" rev-parse HEAD~1)"
        "$GIT" update-ref refs/signals/todo__2 "$("$GIT" rev-parse HEAD)"
        "$GIT" update-ref refs/remotes/origin/main "$("$GIT" rev-parse HEAD~2)"
        "$GIT" branch a/b HEAD~3
    ) >"$WORK/fixture.log" 2>&1
}

FIX=$WORK/fixture
PACK=$WORK/fixture-packed
gen_fixture "$FIX" || { echo FIXTURE_FAIL; exit 1; }
cp -a "$FIX" "$PACK" || { echo PACK_COPY_FAIL; exit 1; }
"$GIT" -C "$PACK" gc -q >"$WORK/fixture-gc.log" 2>&1 || { echo PACK_GC_FAIL; exit 1; }

# Входы для команд, читающих stdin.
printf 'HEAD\nHEAD^{tree}\nHEAD:a.txt\n' >"$WORK/stdin-batchcheck"
printf 'HEAD\nHEAD:a.txt\n' >"$WORK/stdin-batch"
printf 'hello from device\n' >"$WORK/stdin-hash"
"$GIT" -C "$FIX" rev-parse HEAD:a.txt >"$WORK/stdin-mktree-blob"
BLOBA=$(cat "$WORK/stdin-mktree-blob")
printf '100644 blob %s\ta.txt\n' "$BLOBA" >"$WORK/stdin-mktree"

# --- состояние репозитория считает НАСТОЯЩИЙ git ----------------------------
# .git: ссылки, fsck --strict и список файлов (имя пака обезличивается, потому
# что оно зависит от содержимого пака; info/refs и objects/info/commit-graph —
# необязательные ускорители git gc, мини-гит их не пишет).
state_out() { # state_out <репозиторий> <префикс>
    ( cd "$1" && "$GIT" for-each-ref --format='%(refname) %(objectname) %(objecttype)' ) >"$2.refs" 2>&1
    ( cd "$1" && "$GIT" fsck --strict ) >"$2.fsck" 2>&1
    ( cd "$1/.git" && find . -type f | sed 's/pack-[0-9a-f][0-9a-f]*/pack-X/' | grep -v -E '^\./(info/refs|objects/info/commit-graph)$' | sort ) >"$2.files" 2>&1
}
remote_state() { # remote_state <префикс> — состояние bare-репозитория у ленты
    ( cd "$WORK/remote.git" && "$GIT" for-each-ref --format='%(refname) %(objectname) %(objecttype)' ) >"$1.refs" 2>&1
    ( cd "$WORK/remote.git" && "$GIT" fsck --strict ) >"$1.fsck" 2>&1
}

# pair <метка> <база> <аргументы> [подготовка] [stdin-файл]
# Аргументы одни и те же: в pg их получает НАСТОЯЩИЙ git, в pm — наш мини-гит.
# Подготовка (если есть) выполняется в обоих репозиториях одинаково; она же
# поднимает bare-репозиторий ../remote.git, состояние которого тоже сверяется.
pair() {
    label=$1; base=$2; args=$3; setup=${4-}; sfd=${5-}
    if [ -n "$setup" ]; then
        printf '%s\tpair_remote\n' "$label" >>"$OUT/manifest"
    else
        printf '%s\tpair\n' "$label" >>"$OUT/manifest"
    fi
    rm -rf "$WORK/pg" "$WORK/pm" "$WORK/remote.git"
    cp -a "$base" "$WORK/pg"
    cp -a "$base" "$WORK/pm"
    if [ -n "$setup" ]; then ( cd "$WORK/pg" && eval "$setup" ) >"$OUT/$label.setup.git" 2>&1; fi
    if [ -n "$sfd" ]; then
        ( cd "$WORK/pg" && eval "\"$GIT\" $args" <"$sfd" ) >"$OUT/$label.git.out" 2>"$OUT/$label.git.err"
    else
        ( cd "$WORK/pg" && eval "\"$GIT\" $args" ) >"$OUT/$label.git.out" 2>"$OUT/$label.git.err"
    fi
    echo $? >"$OUT/$label.git.rc"
    state_out "$WORK/pg" "$OUT/$label.git"
    if [ -n "$setup" ]; then
        remote_state "$OUT/$label.git.remote"
        rm -rf "$WORK/remote.git"
        ( cd "$WORK/pm" && eval "$setup" ) >"$OUT/$label.setup.mg" 2>&1
    fi
    if [ -n "$sfd" ]; then
        ( cd "$WORK/pm" && eval "\"$MG\" $args" <"$sfd" ) >"$OUT/$label.mg.out" 2>"$OUT/$label.mg.err"
    else
        ( cd "$WORK/pm" && eval "\"$MG\" $args" ) >"$OUT/$label.mg.out" 2>"$OUT/$label.mg.err"
    fi
    echo $? >"$OUT/$label.mg.rc"
    state_out "$WORK/pm" "$OUT/$label.mg"
    if [ -n "$setup" ]; then remote_state "$OUT/$label.mg.remote"; fi
}

# --- (а) чтение рыхлой фикстуры, которую собрал НАСТОЯЩИЙ git ---------------
pair rev-parse-HEAD "$FIX" 'rev-parse HEAD'
pair rev-parse-verify "$FIX" 'rev-parse --verify HEAD'
pair rev-parse-main "$FIX" 'rev-parse main'
pair rev-parse-ref "$FIX" 'rev-parse refs/heads/main'
pair rev-parse-tree "$FIX" 'rev-parse HEAD^{tree}'
pair rev-parse-short "$FIX" 'rev-parse --short HEAD'
pair rev-parse-absent "$FIX" 'rev-parse refs/heads/nope'
pair cat-file-type "$FIX" 'cat-file -t HEAD'
pair cat-file-size "$FIX" 'cat-file -s HEAD'
pair cat-file-commit "$FIX" 'cat-file -p HEAD'
pair cat-file-blob "$FIX" 'cat-file -p HEAD:a.txt'
pair cat-file-sub "$FIX" 'cat-file -p HEAD:sub/inner.txt'
pair cat-file-tree "$FIX" 'cat-file -p HEAD^{tree}'
pair cat-file-tag "$FIX" 'cat-file -p atag'
pair cat-file-tagtype "$FIX" 'cat-file -t atag'
pair cat-file-exec "$FIX" 'cat-file -t HEAD:run.sh'
pair cat-file-missing "$FIX" 'cat-file -p HEAD:nope.txt'
pair cat-file-batch-check "$FIX" 'cat-file --batch-check' '' "$WORK/stdin-batchcheck"
pair cat-file-batch "$FIX" 'cat-file --batch' '' "$WORK/stdin-batch"
pair for-each-ref-plain "$FIX" 'for-each-ref'
pair for-each-ref-fmt "$FIX" "for-each-ref --format='%(refname)'"
pair for-each-ref-fmt2 "$FIX" "for-each-ref --format='%(objectname) %(objecttype) %(refname)'"
pair rev-list-head "$FIX" 'rev-list HEAD'
pair rev-list-count "$FIX" 'rev-list --count HEAD'
pair rev-list-side "$FIX" 'rev-list side'
pair log-hash "$FIX" 'log --format=%H'
pair log-hs "$FIX" "log --format='%H %s'"
pair log-side "$FIX" 'log --format=%H side'
pair log-absent "$FIX" 'log --format=%H refs/heads/nope'
pair merge-base-ms "$FIX" 'merge-base main side'
pair merge-base-tt "$FIX" 'merge-base main main'
pair ls-tree-head "$FIX" 'ls-tree HEAD'
pair count-objects-v "$FIX" 'count-objects -v'
pair fsck-strict "$FIX" 'fsck --strict'
pair fsck-plain "$FIX" 'fsck'
pair check-ref-ok "$FIX" 'check-ref-format refs/heads/ok'
pair check-ref-bad "$FIX" 'check-ref-format refs/heads/bad..x'
pair remote-v "$FIX" 'remote -v'
pair remote-add "$FIX" 'remote add origin /tmp/x.git'
pair remote-add-list "$FIX" 'remote add origin /tmp/x.git && remote -v'

# --- (б) чтение УПАКОВАННОЙ фикстуры (её собрал НАСТОЯЩИЙ git gc) -----------
pair pack-cat-file-type "$PACK" 'cat-file -t HEAD'
pair pack-cat-file-blob "$PACK" 'cat-file -p HEAD:a.txt'
pair pack-cat-file-commit "$PACK" 'cat-file -p HEAD'
pair pack-rev-list-count "$PACK" 'rev-list --count HEAD'
pair pack-log "$PACK" "log --format='%H %s'"
pair pack-for-each-ref "$PACK" 'for-each-ref'
pair pack-fsck-strict "$PACK" 'fsck --strict'
pair pack-count-objects "$PACK" 'count-objects -v'
pair pack-rev-parse "$PACK" 'rev-parse HEAD'
pair pack-merge-base "$PACK" 'merge-base main side'

# --- (в) запись: обе стороны делают одно и то же, состояние сверяет git -----
pair w-hash-object "$FIX" 'hash-object -w --stdin' '' "$WORK/stdin-hash"
pair w-mktree "$FIX" 'mktree' '' "$WORK/stdin-mktree"
pair w-commit-tree "$FIX" 'commit-tree HEAD^{tree} -p HEAD -m "made by stand"'
pair w-update-ref "$FIX" "update-ref refs/signals/new \$(\"$GIT\" rev-parse HEAD)"
pair w-update-ref-del "$FIX" 'update-ref -d refs/signals/todo__1'
pair w-pack-refs "$FIX" 'pack-refs --all'
pair w-gc-q "$FIX" 'gc -q'
pair w-gc "$FIX" 'gc'
pair w-bundle-create "$FIX" 'bundle create ../b.bundle --all'
pair w-bundle-create-q "$FIX" 'bundle create -q ../bq.bundle --all'
pair w-bundle-verify "$FIX" 'bundle create -q ../b.bundle --all && bundle verify ../b.bundle'
pair w-bundle-list-heads "$FIX" 'bundle create -q ../b.bundle --all && bundle list-heads ../b.bundle'
pair w-init-plain "$FIX" 'init -q ../newrepo'
pair w-init-branch "$FIX" 'init -q -b trunk ../newrepo'

# --- (г) локальный транспорт: push и fetch к bare-репозиторию ---------------
# Имена ссылок в refspec — ПОЛНЫЕ (refs/heads/...) — ровно как в стенде 35
# основного проекта. Короткая форма «main:main» расходится: git печатает
# «* [new branch]» и создаёт ссылку приёмника, наш мини-гит — «* [new reference]»
# и ссылку не создаёт (названо в отчёте среза 51, мини-гит в этом срезе не правим).
# Fetch в ветку, которая ВЫПИСАНА (checked out), git запрещает (код 128), наш —
# нет; поэтому приёмные имена — удалённые (refs/remotes/origin/main) и новая ветка.
REMOTE_SETUP='rm -rf ../remote.git && "$GIT" init -q --bare ../remote.git'
FETCH_SETUP='rm -rf ../remote.git && "$GIT" init -q --bare ../remote.git && "$GIT" push -q ../remote.git refs/heads/main:refs/heads/main refs/heads/side:refs/heads/side'
pair r-push-q "$FIX" 'push -q ../remote.git refs/heads/main:refs/heads/main' "$REMOTE_SETUP"
pair r-push "$FIX" 'push ../remote.git refs/heads/main:refs/heads/main' "$REMOTE_SETUP"
pair r-push-tag "$FIX" 'push -q ../remote.git refs/tags/atag:refs/tags/atag' "$REMOTE_SETUP"
pair r-push-two "$FIX" 'push -q ../remote.git refs/heads/main:refs/heads/main refs/heads/side:refs/heads/side' "$REMOTE_SETUP"
pair r-fetch-tracking "$FIX" 'fetch ../remote.git refs/heads/main:refs/remotes/origin/main' "$FETCH_SETUP"
pair r-fetch-branch "$FIX" 'fetch ../remote.git refs/heads/side:refs/heads/fetched' "$FETCH_SETUP"

# --- (д) близнецы: git читает то, что записал мини-гит ----------------------
# Один и тот же репозиторий строится НАСТОЯЩИМ git (tg) и нашим мини-гитом (tm)
# одними и теми же командами, потом НАСТОЯЩИЙ git читает оба, и выводы сверяются.
twin() { # twin <каталог> <программа>
    dir=$1; prog=$2
    rm -rf "$dir"
    "$prog" init -q "$dir" >>"$WORK/twin.log" 2>&1 || return 1
    (
        cd "$dir" || exit 1
        printf 'alpha\n' > a.txt
        printf 'beta\n' > b.txt
        B1=$("$prog" hash-object -w a.txt) || exit 1
        B2=$("$prog" hash-object -w b.txt) || exit 1
        T1=$(printf '100644 blob %s\ta.txt\n100644 blob %s\tb.txt\n' "$B1" "$B2" | "$prog" mktree) || exit 1
        C1=$(GIT_AUTHOR_DATE='1700500000 +0000' GIT_COMMITTER_DATE='1700500000 +0000' "$prog" commit-tree "$T1" -m 'first from twin') || exit 1
        "$prog" update-ref refs/heads/main "$C1" || exit 1
        printf 'gamma\n' > a.txt
        B3=$("$prog" hash-object -w a.txt) || exit 1
        T2=$(printf '100644 blob %s\ta.txt\n100644 blob %s\tb.txt\n' "$B3" "$B2" | "$prog" mktree) || exit 1
        C2=$(GIT_AUTHOR_DATE='1700600000 +0000' GIT_COMMITTER_DATE='1700600000 +0000' "$prog" commit-tree "$T2" -p "$C1" -m 'second from twin') || exit 1
        "$prog" update-ref refs/heads/main "$C2" || exit 1
        "$prog" update-ref refs/heads/side "$C1" || exit 1
        "$prog" pack-refs --all || exit 1
    ) >>"$WORK/twin.log" 2>&1
}
TWING=$WORK/tg
TWINM=$WORK/tm
: >"$WORK/twin.log"
twin "$TWING" "$GIT" || { echo TWIN_GIT_FAIL; tail -5 "$WORK/twin.log"; exit 1; }
twin "$TWINM" "$MG" || { echo TWIN_MG_FAIL; tail -5 "$WORK/twin.log"; exit 1; }

# cross <метка> <аргументы>: git по tg, git по tm, наш по tg, наш по tm.
cross() {
    label=$1; args=$2
    printf '%s\tcross\n' "$label" >>"$OUT/manifest"
    ( cd "$TWING" && eval "\"$GIT\" $args" ) >"$OUT/x-$label.git.out" 2>"$OUT/x-$label.git.err"
    echo $? >"$OUT/x-$label.git.rc"
    ( cd "$TWINM" && eval "\"$GIT\" $args" ) >"$OUT/x-$label.mg.out" 2>"$OUT/x-$label.mg.err"
    echo $? >"$OUT/x-$label.mg.rc"
    ( cd "$TWING" && eval "\"$MG\" $args" ) >"$OUT/x-$label.gitmg.out" 2>"$OUT/x-$label.gitmg.err"
    echo $? >"$OUT/x-$label.gitmg.rc"
    ( cd "$TWINM" && eval "\"$MG\" $args" ) >"$OUT/x-$label.mgmg.out" 2>"$OUT/x-$label.mgmg.err"
    echo $? >"$OUT/x-$label.mgmg.rc"
}
cross for-each-ref 'for-each-ref'
cross fsck-strict 'fsck --strict'
cross log-hs "log --format='%H %s'"
cross rev-list-count 'rev-list --count HEAD'
cross cat-file-commit 'cat-file -p HEAD'
cross cat-file-blob 'cat-file -p main:a.txt'
cross ls-tree 'ls-tree HEAD'
cross count-objects 'count-objects -v'

# --- (е) bundle крест-накрест: чужой бандл проверяем своим инструментом ----
BC=$WORK/bc
rm -rf "$BC"
mkdir -p "$BC"
cp -a "$FIX" "$BC/r1"
cp -a "$FIX" "$BC/r2"
( cd "$BC/r1" && "$GIT" bundle create -q ../fromgit.bundle --all ) >"$WORK/bundle.log" 2>&1
( cd "$BC/r2" && "$MG" bundle create -q ../frommg.bundle --all ) >>"$WORK/bundle.log" 2>&1
printf 'xbundle\txbundle\n' >>"$OUT/manifest"
( cd "$BC" && "$GIT" bundle verify fromgit.bundle ) >"$OUT/xb.gitverify.git.out" 2>"$OUT/xb.gitverify.git.err"
echo $? >"$OUT/xb.gitverify.git.rc"
( cd "$BC" && "$GIT" bundle verify frommg.bundle ) >"$OUT/xb.gitverify.mg.out" 2>"$OUT/xb.gitverify.mg.err"
echo $? >"$OUT/xb.gitverify.mg.rc"
( cd "$BC" && "$MG" bundle verify fromgit.bundle ) >"$OUT/xb.mgverify.git.out" 2>"$OUT/xb.mgverify.git.err"
echo $? >"$OUT/xb.mgverify.git.rc"
( cd "$BC" && "$MG" bundle verify frommg.bundle ) >"$OUT/xb.mgverify.mg.out" 2>"$OUT/xb.mgverify.mg.err"
echo $? >"$OUT/xb.mgverify.mg.rc"
printf 'xlistheads\txlistheads\n' >>"$OUT/manifest"
( cd "$BC" && "$GIT" bundle list-heads fromgit.bundle ) >"$OUT/xl.gitverify.git.out" 2>&1
echo $? >"$OUT/xl.gitverify.git.rc"
( cd "$BC" && "$GIT" bundle list-heads frommg.bundle ) >"$OUT/xl.gitverify.mg.out" 2>&1
echo $? >"$OUT/xl.gitverify.mg.rc"
( cd "$BC" && "$MG" bundle list-heads fromgit.bundle ) >"$OUT/xl.mgverify.git.out" 2>&1
echo $? >"$OUT/xl.mgverify.git.rc"
( cd "$BC" && "$MG" bundle list-heads frommg.bundle ) >"$OUT/xl.mgverify.mg.out" 2>&1
echo $? >"$OUT/xl.mgverify.mg.rc"

# --- (ж) что насчитал git на устройстве по фикстуре (сверит хост) -----------
"$GIT" -C "$FIX" rev-parse HEAD >"$OUT/ref-head" 2>&1
"$GIT" -C "$FIX" for-each-ref --format='%(refname) %(objectname)' >"$OUT/ref-refs" 2>&1
"$GIT" -C "$FIX" log --format='%H %s' >"$OUT/ref-log" 2>&1
"$GIT" -C "$FIX" rev-list --count --all >"$OUT/ref-count" 2>&1
echo DEVICE_DONE
DEVICE

dpush "$OUT/device-stand.sh" "$WORK-run.sh" || {
    echo "git-device-stand: push сценария не удался" >&2; exit 4
}
echo "git-device-stand: прогон на устройстве (лог $OUT/device.log)"
timeout 1800 "$ADB" -s "$SERIAL" shell "sh $WORK-run.sh $DEV" >"$OUT/device.log" 2>&1
tr -d '\r' <"$OUT/device.log" >"$OUT/device.clean.log"
if ! grep -q '^DEVICE_DONE' "$OUT/device.clean.log"; then
    echo "git-device-stand: сценарий на устройстве не дошёл до конца:" >&2
    tail -12 "$OUT/device.clean.log" >&2
    exit 5
fi

# --- 3. забираем результаты и сравниваем на хосте ---------------------------
timeout 300 "$ADB" -s "$SERIAL" pull "$WORK/out" "$OUT/out" >"$OUT/pull.log" 2>&1 || {
    echo "git-device-stand: не удалось забрать out с устройства" >&2; exit 4
}
RES=$OUT/out

PASS=0
FAIL=0
NPAIR=0
NCROSS=0
NXBUNDLE=0
NEXTRA=0
pass() {
    PASS=$((PASS + 1))
    NEXTRA=$((NEXTRA + 1))
}
fail() {
    FAIL=$((FAIL + 1))
    echo "FAIL: $*" >&2
}

# Нормализация путей устройства и имён паков (они зависят от содержимого).
norm() { # norm <файл> <куда>
    sed -e "s#$WORK/pg#<REPO>#g" -e "s#$WORK/pm#<REPO>#g" \
        -e "s#$WORK/tg#<TWIN>#g" -e "s#$WORK/tm#<TWIN>#g" \
        -e "s#$WORK/remote.git#<REMOTE>#g" -e "s#$WORK/bc#<BC>#g" \
        -e "s#$WORK#<WORK>#g" -e "s#$DEV#<DEV>#g" \
        -e 's#pack-[0-9a-f]\{40\}#pack-X#g' "$1" >"$2" 2>/dev/null
}
cmp_norm() { # cmp_norm <имя-сравнения> <файл1> <файл2>
    norm "$2" "$OUT/.n1"
    norm "$3" "$OUT/.n2"
    if cmp -s "$OUT/.n1" "$OUT/.n2"; then
        return 0
    fi
    echo "  -- $1 --" >&2
    diff "$OUT/.n1" "$OUT/.n2" 2>/dev/null | head -8 | sed 's/^/    /' >&2
    return 1
}
cmp_raw() { # cmp_raw <имя-сравнения> <файл1> <файл2>
    if cmp -s "$2" "$3"; then return 0; fi
    echo "  -- $1 --" >&2
    diff "$2" "$3" 2>/dev/null | head -8 | sed 's/^/    /' >&2
    return 1
}

# --- 4. сверки по манифесту -------------------------------------------------
TAB=$(printf '\t')
while IFS="$TAB" read -r label kind; do
    [ -n "$label" ] || continue
    case "$kind" in
    pair | pair_remote)
        NPAIR=$((NPAIR + 1))
        ok=1
        cmp_norm "$label stdout" "$RES/$label.git.out" "$RES/$label.mg.out" || ok=0
        cmp_norm "$label stderr" "$RES/$label.git.err" "$RES/$label.mg.err" || ok=0
        cmp_raw "$label код" "$RES/$label.git.rc" "$RES/$label.mg.rc" || ok=0
        cmp_norm "$label for-each-ref" "$RES/$label.git.refs" "$RES/$label.mg.refs" || ok=0
        cmp_norm "$label fsck --strict" "$RES/$label.git.fsck" "$RES/$label.mg.fsck" || ok=0
        cmp_norm "$label файлы .git" "$RES/$label.git.files" "$RES/$label.mg.files" || ok=0
        if [ "$kind" = pair_remote ]; then
            cmp_norm "$label состояние remote" "$RES/$label.git.remote.refs" "$RES/$label.mg.remote.refs" || ok=0
            cmp_norm "$label fsck remote" "$RES/$label.git.remote.fsck" "$RES/$label.mg.remote.fsck" || ok=0
        fi
        if [ "$ok" = 1 ]; then
            PASS=$((PASS + 1))
        else
            FAIL=$((FAIL + 1))
            echo "FAIL: сверка $label" >&2
        fi
        ;;
    cross)
        NCROSS=$((NCROSS + 1))
        ok=1
        cmp_norm "$label: git читает репо git и репо мини-гита (stdout)" \
            "$RES/x-$label.git.out" "$RES/x-$label.mg.out" || ok=0
        cmp_norm "$label: git читает репо git и репо мини-гита (stderr)" \
            "$RES/x-$label.git.err" "$RES/x-$label.mg.err" || ok=0
        cmp_raw "$label: git читает репо git и репо мини-гита (код)" \
            "$RES/x-$label.git.rc" "$RES/x-$label.mg.rc" || ok=0
        cmp_norm "$label: наш по репо git и по репо мини-гита" \
            "$RES/x-$label.gitmg.out" "$RES/x-$label.mgmg.out" || ok=0
        cmp_raw "$label: наш по репо git и по репо мини-гита (код)" \
            "$RES/x-$label.gitmg.rc" "$RES/x-$label.mgmg.rc" || ok=0
        cmp_norm "$label: наш против git на репо git" \
            "$RES/x-$label.git.out" "$RES/x-$label.gitmg.out" || ok=0
        if [ "$ok" = 1 ]; then
            PASS=$((PASS + 1))
        else
            FAIL=$((FAIL + 1))
            echo "FAIL: сверка $label" >&2
        fi
        ;;
    xbundle)
        NXBUNDLE=$((NXBUNDLE + 1))
        ok=1
        for side in gitverify mgverify; do
            cmp_norm "bundle verify: $side, бандл git против бандла мини-гита" \
                "$RES/xb.$side.git.out" "$RES/xb.$side.mg.out" || ok=0
            cmp_raw "bundle verify: код ($side)" \
                "$RES/xb.$side.git.rc" "$RES/xb.$side.mg.rc" || ok=0
        done
        cmp_norm "bundle verify: git против мини-гита на бандле git" \
            "$RES/xb.gitverify.git.out" "$RES/xb.mgverify.git.out" || ok=0
        cmp_norm "bundle verify: git против мини-гита на бандле мини-гита" \
            "$RES/xb.gitverify.mg.out" "$RES/xb.mgverify.mg.out" || ok=0
        if [ "$ok" = 1 ]; then
            PASS=$((PASS + 1))
        else
            FAIL=$((FAIL + 1))
            echo "FAIL: сверка bundle verify" >&2
        fi
        ;;
    xlistheads)
        NXBUNDLE=$((NXBUNDLE + 1))
        ok=1
        for side in gitverify mgverify; do
            cmp_norm "bundle list-heads: $side, бандл git против бандла мини-гита" \
                "$RES/xl.$side.git.out" "$RES/xl.$side.mg.out" || ok=0
            cmp_raw "bundle list-heads: код ($side)" \
                "$RES/xl.$side.git.rc" "$RES/xl.$side.mg.rc" || ok=0
        done
        cmp_norm "bundle list-heads: git против мини-гита на бандле git" \
            "$RES/xl.gitverify.git.out" "$RES/xl.mgverify.git.out" || ok=0
        if [ "$ok" = 1 ]; then
            PASS=$((PASS + 1))
        else
            FAIL=$((FAIL + 1))
            echo "FAIL: сверка bundle list-heads" >&2
        fi
        ;;
    *) fail "неизвестный вид сверки в манифесте: $label $kind" ;;
    esac
done <"$RES/manifest"

# --- 5. версия настоящего git на устройстве ---------------------------------
if [ "$(cat "$OUT/git-version.txt" 2>/dev/null)" = "git version 2.53.0" ]; then
    pass
else
    fail "git --version на устройстве: [$(cat "$OUT/git-version.txt" 2>/dev/null)]"
fi

# --- 6. git на устройстве считает те же SHA, что git на хосте ---------------
# Тот же детерминированный рецепт фикстуры — настоящим git на этой машине.
HOSTFIX=$OUT/host-fixture
(
    rm -rf "$HOSTFIX"
    export GIT_AUTHOR_NAME='A U Thor' GIT_AUTHOR_EMAIL='author@example.invalid'
    export GIT_COMMITTER_NAME='C O Mitter' GIT_COMMITTER_EMAIL='committer@example.invalid'
    export GIT_CONFIG_NOSYSTEM=1 TZ=UTC LC_ALL=C
    git init -q -b main "$HOSTFIX" || exit 1
    cd "$HOSTFIX" || exit 1
    mkdir -p sub/deep
    printf 'one\n' >a.txt
    printf 'inner\n' >sub/inner.txt
    printf 'deep\n' >sub/deep/x.txt
    : >empty.txt
    GIT_AUTHOR_DATE='1700000000 +0000' GIT_COMMITTER_DATE='1700000000 +0000' git add -A
    GIT_AUTHOR_DATE='1700000000 +0000' GIT_COMMITTER_DATE='1700000000 +0000' git commit -qm 'first commit' || exit 1
    printf 'two\n' >b.txt
    printf '#!/bin/sh\necho hi\n' >run.sh
    chmod 755 run.sh
    git add -A
    GIT_AUTHOR_DATE='1700100000 +0000' GIT_COMMITTER_DATE='1700100000 +0000' git commit -qm 'second commit' || exit 1
    git tag v1
    GIT_COMMITTER_DATE='1700100000 +0000' git tag -a -m 'tag of second' atag
    printf 'three\n' >c.txt
    ln -s a.txt link.txt
    git add -A
    GIT_AUTHOR_DATE='1700200000 +0000' GIT_COMMITTER_DATE='1700200000 +0000' git commit -qm 'third commit' || exit 1
    git checkout -q -b side HEAD~2 || exit 1
    printf 'side\n' >s.txt
    git add -A
    GIT_AUTHOR_DATE='1700300000 +0000' GIT_COMMITTER_DATE='1700300000 +0000' git commit -qm 'side commit' || exit 1
    git checkout -q main || exit 1
    GIT_AUTHOR_DATE='1700400000 +0000' GIT_COMMITTER_DATE='1700400000 +0000' git merge -q --no-ff -m 'merge side' side || exit 1
    git update-ref refs/signals/todo__1 "$(git rev-parse HEAD~1)"
    git update-ref refs/signals/todo__2 "$(git rev-parse HEAD)"
    git update-ref refs/remotes/origin/main "$(git rev-parse HEAD~2)"
    git branch a/b HEAD~3
) >"$OUT/host-fixture.log" 2>&1
if [ -d "$HOSTFIX/.git" ]; then
    git -C "$HOSTFIX" rev-parse HEAD >"$OUT/host-head" 2>&1
    git -C "$HOSTFIX" for-each-ref --format='%(refname) %(objectname)' >"$OUT/host-refs" 2>&1
    git -C "$HOSTFIX" log --format='%H %s' >"$OUT/host-log" 2>&1
    git -C "$HOSTFIX" rev-list --count --all >"$OUT/host-count" 2>&1
    for what in head refs log count; do
        if cmp -s "$OUT/host-$what" "$RES/ref-$what"; then
            pass
        else
            fail "git на устройстве и git на хосте разошлись: $what"
            diff "$OUT/host-$what" "$RES/ref-$what" 2>/dev/null | head -6 | sed 's/^/    /' >&2
        fi
    done
else
    fail "не собралась эталонная фикстура на хосте (см. $OUT/host-fixture.log)"
fi

total=$((PASS + FAIL))
echo
if [ "$FAIL" -eq 0 ] && [ "$total" -ge 20 ]; then
    echo "git-device-stand: PASS — $total сверок на устройстве ($NPAIR пар git против мини-гита, $NCROSS близнецов «git читает наше», $NXBUNDLE крест-накрест по bundle, $NEXTRA прочих)"
    exit 0
fi
if [ "$FAIL" -eq 0 ]; then
    echo "git-device-stand: FAIL — сверок меньше двадцати: $total" >&2
    exit 1
fi
echo "git-device-stand: FAIL — провалов $FAIL из $total" >&2
exit 1
