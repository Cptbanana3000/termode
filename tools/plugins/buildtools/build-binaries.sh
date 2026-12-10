#!/usr/bin/env bash
set -euo pipefail

# Cross-compile GNU Make 4.4.1 and TinyCC (arm64-linux-android24) for the
# Termode W^X companion plugin APK (com.termode.plugin.buildtools).

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK_DIR="$SCRIPT_DIR/work"
SRC_MAKE="$WORK_DIR/make-4.4.1"
SRC_TCC="$WORK_DIR/tinycc"
APP_DIR="$SCRIPT_DIR/app"
JNILIBS_DIR="$APP_DIR/src/main/jniLibs/arm64-v8a"
JNILIBS_WIN="$(cygpath -m "$JNILIBS_DIR")"
ASSETS_DIR="$APP_DIR/src/main/assets"

NDK_VERSION="${ANDROID_NDK_VERSION:-28.2.13676358}"
if [ -n "${ANDROID_NDK_HOME:-}" ]; then
  NDK_DIR="$(cygpath -u "$ANDROID_NDK_HOME")"
  NDK_WIN="$(cygpath -m "$ANDROID_NDK_HOME")"
else
  NDK_BASE="$LOCALAPPDATA/Android/Sdk/ndk/$NDK_VERSION"
  NDK_DIR="$(cygpath -u "$NDK_BASE")"
  NDK_WIN="$(cygpath -m "$NDK_BASE")"
fi

LLVM_BIN="$NDK_DIR/toolchains/llvm/prebuilt/windows-x86_64/bin"
SYSROOT_DIR="$NDK_DIR/toolchains/llvm/prebuilt/windows-x86_64/sysroot"
SYSROOT_WIN="$NDK_WIN/toolchains/llvm/prebuilt/windows-x86_64/sysroot"
NDK_MAKE="$NDK_DIR/prebuilt/windows-x86_64/bin/make.exe"
CLANG="$LLVM_BIN/clang.exe"
AR="$LLVM_BIN/llvm-ar.exe"
RANLIB="$LLVM_BIN/llvm-ranlib.exe"
STRIP="$LLVM_BIN/llvm-strip.exe"
READELF="$LLVM_BIN/llvm-readelf.exe"

TARGET_CC="$CLANG --target=aarch64-linux-android24 --sysroot=$SYSROOT_WIN"

PLUGIN_DATA_DIR="/data/user/0/com.termode.termode/files/usr/share/plugins/buildtools"
TCC_RUNTIME_DIR="$PLUGIN_DATA_DIR/tcc"
TCC_SYSROOT_DIR="$PLUGIN_DATA_DIR/sysroot"

mkdir -p "$JNILIBS_DIR" "$ASSETS_DIR" "$WORK_DIR/stage"

export MSYS2_ARG_CONV_EXCL="*"
PYTHON_BIN="$(command -v python3 || command -v python)"

echo "=== [1/3] Cross-compiling GNU Make 4.4.1 (arm64-v8a) ==="
if [ -f "$JNILIBS_DIR/libtermode_plugin_make_exec.so" ] && [ "${FORCE_REBUILD:-0}" != "1" ]; then
  echo "Skipping GNU Make (already built; set FORCE_REBUILD=1 to rebuild)"
else
"$PYTHON_BIN" - "$(cygpath -m "$SRC_MAKE/src/job.c")" << 'PY'
import sys
path = sys.argv[1]
src = open(path, 'r', encoding='utf-8').read()
target = 'const char *default_shell = "/bin/sh";'
replacement = (
    '#ifdef __ANDROID__\n'
    'const char *default_shell = "/system/bin/sh";\n'
    '#else\n'
    'const char *default_shell = "/bin/sh";\n'
    '#endif'
)
if '#ifdef __ANDROID__' not in src:
    parts = src.rsplit(target, 1)
    assert len(parts) == 2, 'default_shell marker not found'
    src = parts[0] + replacement + parts[1]
    open(path, 'w', encoding='utf-8', newline='\n').write(src)
PY

rm -rf "$WORK_DIR/build-make"
cp -a "$SRC_MAKE" "$WORK_DIR/build-make"
pushd "$WORK_DIR/build-make" >/dev/null
CC="$TARGET_CC" \
AR="$AR" \
RANLIB="$RANLIB" \
MAKE="$NDK_MAKE" \
PKG_CONFIG=false \
CFLAGS="-O2 -fPIE -fPIC" \
LDFLAGS="-pie" \
./configure --prefix=/data/user/0/com.termode.termode/files/usr --host=aarch64-linux-android --without-guile --disable-nls --disable-dependency-tracking --quiet

# Put path macros directly into src/config.h so Windows make->CreateProcess
# quote stripping cannot break -DLIBDIR / -DLOCALEDIR / -DINCLUDEDIR.
"$PYTHON_BIN" - << 'PY'
import re
with open('src/config.h', 'a', encoding='utf-8') as f:
    f.write('\n#ifndef LIBDIR\n#define LIBDIR "/data/user/0/com.termode.termode/files/usr/lib"\n#endif\n')
    f.write('#ifndef LOCALEDIR\n#define LOCALEDIR "/data/user/0/com.termode.termode/files/usr/share/locale"\n#endif\n')
    f.write('#ifndef INCLUDEDIR\n#define INCLUDEDIR "/data/user/0/com.termode.termode/files/usr/include"\n#endif\n')

mk = open('Makefile', 'r', encoding='utf-8').read()
mk = re.sub(r'-D(?:LIBDIR|LOCALEDIR|INCLUDEDIR)=\\?"[^"]*\\?"', '', mk)
open('Makefile', 'w', encoding='utf-8', newline='\n').write(mk)
PY

"$NDK_MAKE" -j8
cp make "$JNILIBS_DIR/libtermode_plugin_make_exec.so"
"$STRIP" "$JNILIBS_WIN/libtermode_plugin_make_exec.so"
popd >/dev/null
fi

echo "=== [2/3] Cross-compiling TinyCC (arm64-v8a) ==="
"$PYTHON_BIN" - "$(cygpath -m "$SRC_TCC/libtcc.c")" << 'PY'
import sys
path = sys.argv[1]
src = open(path, 'r', encoding='utf-8').read()
target = '            void* dl = dlopen(filename, RTLD_GLOBAL | RTLD_LAZY);'
patch = (
    '            void* dl = dlopen(filename, RTLD_GLOBAL | RTLD_LAZY);\n'
    '#ifdef __ANDROID__\n'
    '            if (!dl) {\n'
    '                const char *soname = strrchr(filename, \'/\');\n'
    '                if (soname && soname[1])\n'
    '                    dl = dlopen(soname + 1, RTLD_GLOBAL | RTLD_LAZY);\n'
    '            }\n'
    '#endif'
)
if 'soname + 1' not in src:
    assert target in src, 'dlopen marker not found in libtcc.c'
    src = src.replace(target, patch, 1)
    open(path, 'w', encoding='utf-8', newline='\n').write(src)
PY

rm -rf "$WORK_DIR/build-tcc"
mkdir -p "$WORK_DIR/build-tcc"
pushd "$WORK_DIR/build-tcc" >/dev/null

"$SRC_TCC/configure" \
  --cpu=aarch64 \
  --targetos=Android \
  --sysroot="$TCC_SYSROOT_DIR" \
  --tccdir="$TCC_RUNTIME_DIR" \
  --sysincludepaths="{B}/include:{R}/include:{R}/include/aarch64-linux-android" \
  --libpaths="{B}:{R}/lib:/system/lib64" \
  --crtprefix="{R}/lib" \
  --elfinterp="/system/bin/linker64" \
  --tcc-switches="-D__ANDROID__" \
  --config-pie \
  --config-bcheck=no \
  --cc="gcc" \
  --extra-cflags="-O2 -fPIE -fPIC" \
  --extra-ldflags="-pie" \
  -q

# Generate tccdefs_.h using host gcc on Windows
gcc "$(cygpath -m "$SRC_TCC/conftest.c")" -DC2STR -o c2str.exe
./c2str.exe "$(cygpath -m "$SRC_TCC/include/tccdefs.h")" tccdefs_.h

# Write all Android string-literal config defines cleanly into config.h
cat >> config.h << EOF
#undef CONFIG_TCCDIR
#define CONFIG_TCCDIR "$TCC_RUNTIME_DIR"
#undef CONFIG_SYSROOT
#define CONFIG_SYSROOT "$TCC_SYSROOT_DIR"
#undef CONFIG_TCC_CRTPREFIX
#define CONFIG_TCC_CRTPREFIX "{R}/lib"
#undef CONFIG_TCC_LIBPATHS
#define CONFIG_TCC_LIBPATHS "{B}:{R}/lib:/system/lib64"
#undef CONFIG_TCC_SYSINCLUDEPATHS
#define CONFIG_TCC_SYSINCLUDEPATHS "{B}/include:{R}/include:{R}/include/aarch64-linux-android"
#undef CONFIG_TCC_ELFINTERP
#define CONFIG_TCC_ELFINTERP "/system/bin/linker64"
#undef CONFIG_TCC_SWITCHES
#define CONFIG_TCC_SWITCHES "-D__ANDROID__"
#define CONFIG_TCC_BCHECK 0
#define CONFIG_TCC_BACKTRACE 1
EOF

TCC_CFLAGS=(
  --target=aarch64-linux-android24
  --sysroot="$SYSROOT_WIN"
  -O2 -fPIE -fPIC
  -I. -I"$(cygpath -m "$SRC_TCC")"
  -DTCC_TARGET_ARM64=1
  -DTARGETOS_ANDROID=1
  -DCONFIG_TCC_PIE=1
  -DCONFIG_NEW_DTAGS=1
  -DCONFIG_TCC_RPATH=0
)

TCC_SRCS=(
  tcc.c libtcc.c tccpp.c tccgen.c tccdbg.c
  tccelf.c tccasm.c tccrun.c arm64-gen.c arm64-link.c arm64-asm.c
)
TCC_OBJS=()
for f in "${TCC_SRCS[@]}"; do
  obj="${f%.c}.o"
  "$CLANG" "${TCC_CFLAGS[@]}" -DONE_SOURCE=0 -c "$(cygpath -m "$SRC_TCC/$f")" -o "$obj"
  TCC_OBJS+=("$obj")
done

"$CLANG" --target=aarch64-linux-android24 --sysroot="$SYSROOT_WIN" -pie \
  "${TCC_OBJS[@]}" -lm -ldl -o tcc
cp tcc "$JNILIBS_DIR/libtermode_plugin_tcc_exec.so"
"$STRIP" "$JNILIBS_WIN/libtermode_plugin_tcc_exec.so"

# Compile TinyCC ARM64 runtime objects (libtcc1.a + runmain.o + bt-*.o)
RT_DIR="$WORK_DIR/stage/tcc"
RT_WIN="$(cygpath -m "$RT_DIR")"
rm -rf "$RT_DIR"
mkdir -p "$RT_DIR/include"
cp "$SRC_TCC/include/"*.h "$RT_DIR/include/"

RT_CFLAGS=(
  --target=aarch64-linux-android24
  --sysroot="$SYSROOT_WIN"
  -O2 -fPIC -fno-omit-frame-pointer
  -Wno-unused-function -Wno-unused-variable
  -D__arm64_clear_cache=__builtin___clear_cache
  -I. -I"$(cygpath -m "$SRC_TCC")"
)
LIBTCC1_SRCS=(
  lib/lib-arm64.c
  lib/stdatomic.c
  lib/atomic.S
  lib/builtin.c
  lib/alloca.S
  lib/alloca-bt.S
  lib/armflush.c
  lib/dsohandle.c
)
LIBTCC1_OBJS=()
for f in "${LIBTCC1_SRCS[@]}"; do
  obj="rt_$(basename "${f%.*}.o")"
  "$CLANG" "${RT_CFLAGS[@]}" -c "$(cygpath -m "$SRC_TCC/$f")" -o "$obj"
  LIBTCC1_OBJS+=("$obj")
done
"$AR" rcs "$RT_WIN/libtcc1.a" "${LIBTCC1_OBJS[@]}"

for extra in runmain bt-exe bt-log; do
  "$CLANG" "${RT_CFLAGS[@]}" -c "$(cygpath -m "$SRC_TCC/lib/$extra.c")" -o "$RT_WIN/$extra.o"
done

popd >/dev/null

echo "=== [3/3] Packaging minimal Bionic C sysroot (headers + CRT + stub libs) ==="
SYS_STAGE="$WORK_DIR/stage/sysroot"
rm -rf "$SYS_STAGE"
mkdir -p "$SYS_STAGE/include" "$SYS_STAGE/lib"

"$PYTHON_BIN" - "$(cygpath -m "$SYSROOT_DIR/usr/include")" "$(cygpath -m "$SYS_STAGE/include")" << 'PY'
import os, shutil, sys
src_inc, dst_inc = sys.argv[1], sys.argv[2]
skip_top = {'c++', 'arm-linux-androideabi', 'i686-linux-android', 'riscv64-linux-android', 'x86_64-linux-android'}
for entry in os.listdir(src_inc):
    if entry in skip_top:
        continue
    s = os.path.join(src_inc, entry)
    d = os.path.join(dst_inc, entry)
    if os.path.isdir(s):
        shutil.copytree(s, d, dirs_exist_ok=True)
    else:
        shutil.copy2(s, d)
PY

NDK_LIB24="$SYSROOT_DIR/usr/lib/aarch64-linux-android/24"
for obj in crtbegin_dynamic.o crtend_android.o crtbegin_so.o crtend_so.o libc.so libm.so libdl.so libz.so liblog.so; do
  cp "$NDK_LIB24/$obj" "$SYS_STAGE/lib/"
done

tar -czf "$ASSETS_DIR/buildtools-sysroot.tgz" -C "$WORK_DIR/stage" tcc sysroot

echo "=== Build summary ==="
ls -lh "$JNILIBS_DIR" "$ASSETS_DIR/buildtools-sysroot.tgz"
"$READELF" -d "$JNILIBS_WIN/libtermode_plugin_make_exec.so" | grep NEEDED || true
"$READELF" -d "$JNILIBS_WIN/libtermode_plugin_tcc_exec.so" | grep NEEDED || true
