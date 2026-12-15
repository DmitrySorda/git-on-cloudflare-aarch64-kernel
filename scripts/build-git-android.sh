#!/bin/bash
# Сборка НАСТОЯЩЕГО git 2.53.0 под Android (aarch64, NDK 27.3, bionic, API 21).
#
#   scripts/build-git-android.sh           — скачать (если нет), собрать zlib и git
#   scripts/build-git-android.sh --clean   — снести build/git-android и собрать заново
#
# Результат: build/git-android/git (ELF64 AArch64, PIE, динамически с bionic),
#            build/git-android/templates (шаблоны для git init),
#            build/git-android/build.log, build/git-android/make.log.
#
# Конфигурация git: NO_OPENSSL, NO_CURL, NO_EXPAT, NO_GETTEXT, NO_TCLTK, NO_PERL,
# NO_PYTHON, NO_ICONV, NO_INSTALL_HARDLINKS, SHELL_PATH=/system/bin/sh, зок через
# статическую libz.a (собрана ниже). Что bionic не даёт — выясняется пробной
# сборкой (strlcpy/strcasestr/sysinfo/sync_file_range/regex REG_STARTEND) и
# записывается в config.mak; всё это печатается в лог.
#
# Память: сборка тяжёлая — запускать через ../tools/memguard.sh run; параллельность
# сборки жёстко не больше -j2 (JOBS переопределяется, но по умолчанию 2).
set -u

HERE=$(cd "$(dirname "$0")" && pwd)
ROOT=$(cd "$HERE/.." && pwd)
NDK=${NDK:-${ANDROID_NDK_HOME:-$HOME/Android/Sdk/ndk/27.3.13750724}}
TCBIN=$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin
CC=${CC:-$TCBIN/aarch64-linux-android21-clang}
AR=$TCBIN/llvm-ar
RANLIB=$TCBIN/llvm-ranlib
GIT_VER=2.53.0
ZLIB_VER=1.3.1
GIT_URL=https://www.kernel.org/pub/software/scm/git/git-$GIT_VER.tar.gz
ZLIB_URL=https://github.com/madler/zlib/releases/download/v$ZLIB_VER/zlib-$ZLIB_VER.tar.gz
OUT=$ROOT/build/git-android
SRC=$OUT/src
TARBALLS=$SRC/tarballs
GITSRC=$SRC/git-$GIT_VER
ZSRC=$SRC/zlib-$ZLIB_VER
ZPREFIX=$OUT/zlib
JOBS=${JOBS:-2}
CLEAN=0
for arg in "$@"; do
    case "$arg" in
    --clean) CLEAN=1 ;;
    -h | --help)
        sed -n '2,22p' "$0"; exit 0
        ;;
    *)
        echo "build-git-android: неизвестный аргумент $arg" >&2; exit 2
        ;;
    esac
done
case "$JOBS" in '' | *[!0-9]*)
    echo "build-git-android: JOBS=$JOBS не число" >&2; exit 2
    ;;
esac
if [ "$JOBS" -gt 2 ]; then
    echo "build-git-android: JOBS=$JOBS > 2 — сборка тяжёлая, снижено до 2" >&2
    JOBS=2
fi

[ -x "$CC" ] || {
    echo "build-git-android: нет NDK clang $CC" >&2; exit 2
}
[ -x "$AR" ] && [ -x "$RANLIB" ] || {
    echo "build-git-android: нет llvm-ar/llvm-ranlib в $TCBIN" >&2; exit 2
}
command -v curl >/dev/null 2>&1 || {
    echo "build-git-android: нет curl" >&2; exit 2
}
command -v make >/dev/null 2>&1 || {
    echo "build-git-android: нет make" >&2; exit 2
}

if [ "$CLEAN" -eq 1 ]; then
    echo "build-git-android: --clean — сношу $OUT"
    rm -rf "$OUT"
fi
mkdir -p "$TARBALLS" || exit 2

fetch() { # fetch <url> <файл>
    local url=$1 dst=$2
    [ -s "$dst" ] && return 0
    echo "build-git-android: качаю $url"
    if ! curl -sSL --fail --max-time 600 -o "$dst.part" "$url"; then
        rm -f "$dst.part"; return 1
    fi
    mv "$dst.part" "$dst"
}

echo "build-git-android: NDK $NDK"
echo "build-git-android: CC=$CC"
echo "build-git-android: git $GIT_VER, zlib $ZLIB_VER, -j$JOBS"

fetch "$GIT_URL" "$TARBALLS/git-$GIT_VER.tar.gz" || {
    echo "build-git-android: не скачался git" >&2; exit 1
}
fetch "$ZLIB_URL" "$TARBALLS/zlib-$ZLIB_VER.tar.gz" || {
    echo "build-git-android: не скачался zlib" >&2; exit 1
}
sha256sum "$TARBALLS/git-$GIT_VER.tar.gz" "$TARBALLS/zlib-$ZLIB_VER.tar.gz" | sed 's/^/build-git-android: sha256 /'

[ -d "$GITSRC" ] || tar xzf "$TARBALLS/git-$GIT_VER.tar.gz" -C "$SRC" || {
    echo "build-git-android: не распаковался git" >&2; exit 1
}
[ -d "$ZSRC" ] || tar xzf "$TARBALLS/zlib-$ZLIB_VER.tar.gz" -C "$SRC" || {
    echo "build-git-android: не распаковался zlib" >&2; exit 1
}

# --- zlib: статическая libz.a под NDK --------------------------------------
ZLIB_LOG=$OUT/zlib.log
: >"$ZLIB_LOG"
echo "build-git-android: zlib -> libz.a"
mkdir -p "$ZPREFIX/lib" "$ZPREFIX/include" "$SRC/zbuild" || exit 2
ZLIB_C="adler32 compress crc32 deflate gzclose gzlib gzread gzwrite infback inffast inflate inftrees trees uncompr zutil"
for m in $ZLIB_C; do
    # shellcheck disable=SC2086
    "$CC" -O2 -fPIC -D_LARGEFILE64_SOURCE=1 -I"$ZSRC" -c "$ZSRC/$m.c" -o "$SRC/zbuild/$m.o" >>"$ZLIB_LOG" 2>&1 || {
        echo "build-git-android: zlib $m.c не собрался:" >&2
        tail -n 20 "$ZLIB_LOG" >&2; exit 1
    }
done
rm -f "$ZPREFIX/lib/libz.a"
# shellcheck disable=SC2086
"$AR" rcs "$ZPREFIX/lib/libz.a" $SRC/zbuild/*.o >>"$ZLIB_LOG" 2>&1 || {
    echo "build-git-android: llvm-ar не собрал libz.a" >&2; exit 1
}
"$RANLIB" "$ZPREFIX/lib/libz.a" >>"$ZLIB_LOG" 2>&1 || true
cp -f "$ZSRC/zlib.h" "$ZSRC/zconf.h" "$ZPREFIX/include/" || exit 1
echo "build-git-android: libz.a $(wc -c <"$ZPREFIX/lib/libz.a") байт"

# --- пробы bionic: что есть, чего нет --------------------------------------
probe_cc() { # probe <имя> <исходник> — код 0, если кросс-clang собрал пробу
    local name=$1 body=$2
    printf '%s\n' "$body" >"$SRC/probe_$name.c"
    # shellcheck disable=SC2086
    "$CC" -O0 -D_GNU_SOURCE -Werror=implicit-function-declaration -o "$SRC/probe_$name" \
        "$SRC/probe_$name.c" >"$SRC/probe_$name.log" 2>&1
}
# ПОРЯДОК: имя|исходник|что проверяем
P_STRLCPY=$'#include <string.h>\nint main(void) { char b[8]; return (int)(long)strlcpy(b, "x", sizeof b); }'
P_STRCASESTR=$'#include <string.h>\nint main(void) { return strcasestr("ab", "b") == 0; }'
P_SYSINFO=$'#include <sys/sysinfo.h>\nint main(void) { struct sysinfo s; return sysinfo(&s); }'
P_SYNCFR=$'#include <fcntl.h>\nint main(void) { return sync_file_range(0, 0, 0, 0); }'
P_REGEX=$'#include <regex.h>\nint main(void) { return REG_STARTEND ? 0 : 1; }'
P_PTHREAD=$'#include <pthread.h>\nstatic void *f(void *a) { return a; }\nint main(void) { pthread_t t; return pthread_create(&t, 0, f, 0); }'
P_CANCEL=$'#include <pthread.h>\nint main(void) { int cs; return pthread_setcancelstate(PTHREAD_CANCEL_DISABLE, &cs); }'
P_GETRANDOM=$'#include <sys/random.h>\nint main(void) { char b[4]; return (int)getrandom(b, sizeof b, 0); }'
HAVE_STRLCPY=0
HAVE_STRCASESTR=0
HAVE_SYSINFO=0
HAVE_SYNCFR=0
HAVE_REGEX=0
HAVE_CANCEL=0
HAVE_GETRANDOM=0
probe_cc strlcpy "$P_STRLCPY" && HAVE_STRLCPY=1
probe_cc strcasestr "$P_STRCASESTR" && HAVE_STRCASESTR=1
probe_cc sysinfo "$P_SYSINFO" && HAVE_SYSINFO=1
probe_cc syncfr "$P_SYNCFR" && HAVE_SYNCFR=1
probe_cc regex "$P_REGEX" && HAVE_REGEX=1
probe_cc cancel "$P_CANCEL" && HAVE_CANCEL=1
probe_cc getrandom "$P_GETRANDOM" && HAVE_GETRANDOM=1
probe_cc pthread "$P_PTHREAD" && { echo "build-git-android: pthread в libc — ок"; } || {
    echo "build-git-android: pthread_create без -lpthread не линкуется" >&2; exit 1
}
# -lpthread: в NDK отдельной библиотеки нет (pthread в libc) — проверяем, линкуется ли она,
# и, если нет, PTHREAD_LIBS в config.mak пустой (иначе ld.lld: unable to find library -lpthread).
PTHREAD_LIBS_VAL=""
if "$CC" -O0 -o "$SRC/probe_pthread_lp" "$SRC/probe_pthread.c" -lpthread >"$SRC/probe_pthread_lp.log" 2>&1; then
    PTHREAD_LIBS_VAL="-lpthread"
fi
echo "build-git-android: pthread: в libc да, -lpthread: ${PTHREAD_LIBS_VAL:-нет}"
echo "build-git-android: bionic: strlcpy=$HAVE_STRLCPY strcasestr=$HAVE_STRCASESTR sysinfo=$HAVE_SYSINFO sync_file_range=$HAVE_SYNCFR regex_startend=$HAVE_REGEX pthread_cancel_state=$HAVE_CANCEL getrandom=$HAVE_GETRANDOM"

# --- заголовок-подпорка ----------------------------------------------------
# bionic (API 21) не объявляет и не экспортирует отмену потоков — в stub-библиотеке
# libc.so нет ни pthread_cancel, ни pthread_setcancelstate, а git 2.53 зовёт
# pthread_setcancelstate в run-command.c (atfork_prepare/atfork_parent). Исходники
# git не правим: подпорка включается через -include и делает вызовы пустыми
# (отмена потоков в git больше нигде не используется — проверено grep по *.c).
SHIM=$OUT/include/android-compat.h
if [ "$HAVE_CANCEL" -eq 0 ]; then
    mkdir -p "$OUT/include" || exit 2
    {
        echo "/* Сгенерировано scripts/build-git-android.sh — не править руками. */"
        echo "/* bionic (API 21): pthread_cancel/pthread_setcancelstate отсутствуют; в git"
        echo " * 2.53 они нужны только в run-command.c (atfork_prepare/atfork_parent). */"
        echo "#ifndef GIT_ANDROID_COMPAT_H"
        echo "#define GIT_ANDROID_COMPAT_H"
        echo "#include <pthread.h>"
        echo "#ifndef PTHREAD_CANCEL_DISABLE"
        echo "#define PTHREAD_CANCEL_DISABLE 0"
        echo "#endif"
        echo "#ifndef PTHREAD_CANCEL_ENABLE"
        echo "#define PTHREAD_CANCEL_ENABLE 1"
        echo "#endif"
        echo "static inline int pthread_setcancelstate(int state, int *oldstate)"
        echo "{"
        echo "    (void)state;"
        echo "    if (oldstate)"
        echo "        *oldstate = 0;"
        echo "    return 0;"
        echo "}"
        echo "#endif"
    } >"$SHIM" || exit 1
    COMPAT_INC="-include $SHIM"
else
    COMPAT_INC=""
fi

# --- config.mak ------------------------------------------------------------
# Семантика флагов git: NO_* = YesPlease означает «система этого не даёт, берём
# compat/*.c» (ifdef считает пустое значение «не задано»), HAVE_* = YesPlease —
# наоборот. Поэтому значение подставляется по результату пробы.
no_flag() { if [ "$1" -eq 1 ]; then echo ""; else echo "YesPlease"; fi; }
have_flag() { if [ "$1" -eq 1 ]; then echo "YesPlease"; else echo ""; fi; }
# CSPRNG: у bionic getrandom только с API 28, а собираем под API 21 → даём git его
# штатный запасной путь /dev/urandom (wrapper.c, csprng_bytes).
CSPRNG=""
[ "$HAVE_GETRANDOM" -eq 1 ] && CSPRNG="getrandom"
CFG=$GITSRC/config.mak
{
    echo "# Сгенерировано scripts/build-git-android.sh — не править руками."
    echo "CC = $CC"
    echo "AR = $AR"
    echo "RANLIB = $RANLIB"
    echo "NO_OPENSSL = YesPlease"
    echo "NO_CURL = YesPlease"
    echo "NO_EXPAT = YesPlease"
    echo "NO_GETTEXT = YesPlease"
    echo "NO_TCLTK = YesPlease"
    echo "NO_PERL = YesPlease"
    echo "NO_PYTHON = YesPlease"
    echo "NO_ICONV = YesPlease"
    echo "NO_INSTALL_HARDLINKS = YesPlease"
    echo "SHELL_PATH = /system/bin/sh"
    echo "prefix = /data/local/tmp/git"
    echo "ZLIB_PATH = $ZPREFIX"
    echo "CFLAGS = -O2 -fno-stack-protector $COMPAT_INC"
    echo "NO_STRLCPY = $(no_flag "$HAVE_STRLCPY")"
    echo "NO_STRCASESTR = $(no_flag "$HAVE_STRCASESTR")"
    echo "HAVE_SYSINFO = $(have_flag "$HAVE_SYSINFO")"
    echo "HAVE_SYNC_FILE_RANGE = $(have_flag "$HAVE_SYNCFR")"
    echo "NO_REGEX = $(no_flag "$HAVE_REGEX")"
    echo "CSPRNG_METHOD = $CSPRNG"
    echo "PTHREAD_LIBS = $PTHREAD_LIBS_VAL"
} >"$CFG" || exit 1
sed 's/^/build-git-android: config.mak: /' "$CFG"

# --- git -------------------------------------------------------------------
MAKE_LOG=$OUT/make.log
: >"$MAKE_LOG"
echo "build-git-android: make -C $GITSRC -j$JOBS (лог: $MAKE_LOG)"
# Два прохода, потому что SHELL_PATH нужен разный на хосте и на устройстве:
#   * Makefile запускает генераторы (generate-cmdlist.sh и др.) как
#     $(SHELL_PATH) ./…, а на хосте /system/bin/sh нет → проход 1 идёт с
#     SHELL_PATH=/bin/sh и SHELL=/bin/sh (шелом рецептов make; Makefile пишет
#     SHELL = $(SHELL_PATH), поэтому задаётся в командной строке);
#   * SHELL_PATH компилируется в четыре объекта (run-command.o, help.o,
#     builtin/help.o, builtin/var.o — через -DSHELL_PATH) → проход 2 их
#     пересобирает и перелинковывает git уже с SHELL_PATH=/system/bin/sh.
if ! make -C "$GITSRC" -j"$JOBS" prefix=/data/local/tmp/git SHELL=/bin/sh SHELL_PATH=/bin/sh >"$MAKE_LOG" 2>&1; then
    echo "build-git-android: make (проход 1) НЕ ПРОШЁЛ, хвост $MAKE_LOG:" >&2
    tail -n 30 "$MAKE_LOG" >&2
    exit 1
fi
# Проход 2: SHELL_PATH=/system/bin/sh (то, что есть на устройстве). На хосте его
# нет, поэтому макрос version_gen из shared.mak (он вызывает
# "$(SHELL_PATH) GIT-VERSION-GEN") переопределяется в командной строке — скрипт
# генерирования версии запускается /bin/sh, а в объекты идёт /system/bin/sh.
# Объекты, в которые зашит SHELL_PATH (-DSHELL_PATH): run-command.o (git_shell_path,
# фолбэк exec при ENOEXEC), help.o (shell-path: в состоянии help), builtin/help.o
# (execl(SHELL_PATH, "-c", …)), builtin/var.o (GIT_SHELL_PATH) — их сносим, чтобы
# пересобрались с новым SHELL_PATH даже если GIT-CFLAGS почему-то не изменился.
rm -f "$GITSRC/run-command.o" "$GITSRC/help.o" "$GITSRC/builtin/help.o" "$GITSRC/builtin/var.o" "$GITSRC/git"
VGEN='GIT_BUILT_FROM_COMMIT="$(GIT_BUILT_FROM_COMMIT)" GIT_DATE="$(GIT_DATE)" GIT_USER_AGENT="$(GIT_USER_AGENT)" GIT_VERSION="$(GIT_VERSION_OVERRIDE)" /bin/sh "$(1)/GIT-VERSION-GEN" "$(1)" "$(2)" "$(3)"'
if ! make -C "$GITSRC" -j"$JOBS" prefix=/data/local/tmp/git SHELL=/bin/sh \
    SHELL_PATH=/system/bin/sh "version_gen=$VGEN" >>"$MAKE_LOG" 2>&1; then
    echo "build-git-android: make (проход 2) НЕ ПРОШЁЛ, хвост $MAKE_LOG:" >&2
    tail -n 30 "$MAKE_LOG" >&2
    exit 1
fi

[ -x "$GITSRC/git" ] || {
    echo "build-git-android: нет $GITSRC/git" >&2; exit 1
}
cp -f "$GITSRC/git" "$OUT/git" || exit 1
chmod 755 "$OUT/git"
# Шаблоны для git init (description, info/exclude, hooks/*.sample): на устройстве
# задаётся GIT_TEMPLATE_DIR на этот каталог.
rm -rf "$OUT/templates"
mkdir -p "$OUT/templates"
if [ -d "$GITSRC/templates" ]; then
    cp -R "$GITSRC/templates/." "$OUT/templates/" || exit 1
    rm -f "$OUT/templates/Makefile"
fi

echo "build-git-android: $OUT/git ($(wc -c <"$OUT/git") байт)"
file "$OUT/git" 2>/dev/null | sed 's/^/build-git-android: /'
if file "$OUT/git" 2>/dev/null | grep -q 'ARM aarch64'; then :; else
    echo "build-git-android: собранный файл — не AArch64" >&2; exit 1
fi
{
    echo "дата: $(date '+%Y-%m-%d %H:%M:%S %z')"
    echo "NDK: $NDK"
    echo "git: $GIT_VER, zlib: $ZLIB_VER, -j$JOBS"
    echo "config.mak:"
    sed 's/^/  /' "$CFG"
    echo "файл: $(file "$OUT/git" 2>/dev/null)"
    echo "размер: $(wc -c <"$OUT/git") байт"
} >"$OUT/build.log"
echo "build-git-android: PASS — $OUT/git"
exit 0
