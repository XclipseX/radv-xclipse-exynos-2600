#!/bin/sh
# Build the driver for Android (arm64, API 34) and package it into dist/.
#
# usage: ./build.sh [--target-s26] [path-to-android-ndk]
#   --target-s26 (or TARGET_S26=1) targets Exynos 2600 ARMv9.3 (-march=armv9-a+i8mm+dotprod).
#   Default universal build uses -march=armv8.2-a+fp16+dotprod+crypto (safe on Exynos 1480/A55).
#   LTO=0 disables ThinLTO. BUILD_DIR overrides the build directory.
#   If subprojects/zstd.wrap exists (e.g. via `meson wrap install zstd`), static zstd is enabled.
set -eu

cd "$(dirname "$0")"

TARGET_S26="${TARGET_S26:-0}"
NDK_ARG=""
for arg in "$@"; do
   case "$arg" in
      --target-s26) TARGET_S26=1 ;;
      *) NDK_ARG="$arg" ;;
   esac
done

NDK="${NDK_ARG:-${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-}}}"
if [ -z "$NDK" ] || [ ! -d "$NDK" ]; then
   echo "error: pass the Android NDK path or set ANDROID_NDK_HOME" >&2
   exit 1
fi

case "$(uname -s)" in
   Linux*) HOST=linux-x86_64; EXE=; WRAP=; DEFAULT_LTO=1 ;;
   Darwin*) HOST=darwin-x86_64; EXE=; WRAP=; DEFAULT_LTO=1 ;;
   MINGW*|MSYS*|CYGWIN*) HOST=windows-x86_64; EXE=.exe; WRAP=.cmd; DEFAULT_LTO=0 ;;
   *) echo "error: unsupported host $(uname -s)" >&2; exit 1 ;;
esac

LTO="${LTO:-$DEFAULT_LTO}"

if [ "$TARGET_S26" = "1" ]; then
   MARCH_FLAG="-march=armv9-a+i8mm+dotprod"
   DEFAULT_BUILD="build-android-s26"
else
   MARCH_FLAG="-march=armv8.2-a+fp16+dotprod+crypto"
   DEFAULT_BUILD="build-android"
fi

BIN="$NDK/toolchains/llvm/prebuilt/$HOST/bin"
if [ ! -x "$BIN/aarch64-linux-android34-clang$WRAP" ] && [ ! -f "$BIN/aarch64-linux-android34-clang$WRAP" ]; then
   echo "error: no API 34 arm64 compiler in $BIN" >&2
   exit 1
fi

if [ ! -f "$BIN/llvm-strip$EXE" ]; then
   echo "error: llvm-strip not found in $BIN" >&2
   exit 1
fi

PYTHON=python3
command -v "$PYTHON" >/dev/null 2>&1 || PYTHON=python
for tool in meson ninja "$PYTHON" glslangValidator; do
   if ! command -v "$tool" >/dev/null 2>&1; then
      echo "error: $tool not found in PATH" >&2
      exit 1
   fi
done

BUILD="${BUILD_DIR:-$DEFAULT_BUILD}"
mkdir -p "$BUILD"

cat > "$BUILD/cross.ini" <<EOF
[binaries]
c = '$BIN/aarch64-linux-android34-clang$WRAP'
cpp = '$BIN/aarch64-linux-android34-clang++$WRAP'
ar = '$BIN/llvm-ar$EXE'
strip = '$BIN/llvm-strip$EXE'

[properties]
cpp_link_args = ['-static-libstdc++']

[host_machine]
system = 'android'
cpu_family = 'aarch64'
cpu = 'aarch64'
endian = 'little'
EOF

LTO_ARGS=""
if [ "$LTO" = "1" ]; then
   LTO_ARGS="-Db_lto=true -Db_lto_mode=thin -Dallow-broken-lto=true"
fi

if [ -f subprojects/zstd.wrap ]; then
   ZSTD_ARGS="-Dzstd=enabled -Dzstd:default_library=static --force-fallback-for=expat,libdrm,zlib,zstd"
else
   ZSTD_ARGS="-Dzstd=disabled --force-fallback-for=expat,libdrm,zlib"
fi

if [ ! -f "$BUILD/build.ninja" ]; then
   # shellcheck disable=SC2086
   meson setup "$BUILD" --cross-file "$BUILD/cross.ini" \
      -Dbuildtype=release -Db_ndebug=true $LTO_ARGS \
      -Dplatforms=android -Dplatform-sdk-version=34 -Dandroid-stub=true -Dandroid-strict=false \
      -Dandroid-libbacktrace=disabled \
      -Dvulkan-drivers=amd -Dgallium-drivers= -Dvulkan-layers= -Dtools= \
      -Dllvm=disabled -Dlmsensors=disabled -Dperfetto=false \
      -Dglx=disabled -Dgbm=disabled -Degl=disabled -Dgles1=disabled -Dgles2=disabled \
      -Dallow-fallback-for=libdrm,perfetto $ZSTD_ARGS \
      -Dlibdrm:default_library=static -Dexpat:default_library=static -Dzlib:default_library=static \
      "-Dc_args=$MARCH_FLAG" "-Dcpp_args=$MARCH_FLAG"
fi

ninja -C "$BUILD" src/amd/vulkan/libvulkan_radeon.so

mkdir -p dist
"$BIN/llvm-strip$EXE" -o "$BUILD/vulkan.radeon.so" "$BUILD/src/amd/vulkan/libvulkan_radeon.so"
"$PYTHON" android/package.py "$BUILD/vulkan.radeon.so" dist
