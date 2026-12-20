#!/usr/bin/env bash
# Build the upstream Apple dependencies once, then link the interpreter from source.
set -euo pipefail
ROOT="$PWD"
HERE="$ROOT/build/vendor/emulators/xbox360"
WORK="$ROOT/build/engine"
SOURCE="$WORK/source"
OUT="$WORK/build"
export HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1
command -v ninja >/dev/null || brew install ninja
command -v ccache >/dev/null || brew install ccache
export CCACHE_DIR="$ROOT/build/ccache" CCACHE_BASEDIR="$ROOT" CCACHE_MAXSIZE=2200M
export CCACHE_SLOPPINESS=time_macros,include_file_mtime,include_file_ctime
export CMAKE_C_COMPILER_LAUNCHER=ccache CMAKE_CXX_COMPILER_LAUNCHER=ccache
export CMAKE_OBJC_COMPILER_LAUNCHER=ccache CMAKE_OBJCXX_COMPILER_LAUNCHER=ccache
mkdir -p "$WORK"
trap 'ccache --show-stats || true' EXIT
# Xcode 26 can ship the metal driver without the actual toolchain. Probe a
# compile, since locating the driver alone also succeeds on those runners.
check_metal_compiler() {
    printf '%s\n' 'kernel void verify_toolchain(device unsigned *out [[buffer(0)]], unsigned i [[thread_position_in_grid]]) { out[i] = i; }' > "$WORK/probe.metal"
    xcrun --sdk iphoneos metal -c "$WORK/probe.metal" -o "$WORK/probe.air"
}
if ! check_metal_compiler; then
    xcodebuild -downloadComponent MetalToolchain
    check_metal_compiler
fi
python3 "$HERE/stage.py" "$HERE/X360iOS" "$SOURCE"
python3 Engine/prepare.py "$SOURCE" "$HERE"
(cd "$SOURCE"; python3 xenia-build.py slang)
export SLANGC_PATH="$(find "$SOURCE/.slang" -type f -name slangc -print -quit)"
test -x "$SLANGC_PATH"
common=(-G Ninja -DCMAKE_BUILD_TYPE=Release -DXENIA_BUILD_TESTS=OFF -DXENIA_BUILD_MISC=OFF -DXENIA_ENABLE_LTO=OFF
    "-DXENIA_DATA_REPOS_DIR=$HERE/data_repos" "-DXENIA_IOS_COMPATIBILITY_DATA_DIR=$HERE/data_repos/game-compatibility")
run_compiler() {
    local logfile="$1"
    shift
    if ! "$@" >"$WORK/$logfile.log" 2>&1; then
        grep -E -B1 -A4 'error:|FAILED:|Undefined symbols|fatal error|ninja: error|CMake Error' "$WORK/$logfile.log" | head -120 || true
        grep -E -A55 '^Undefined symbols' "$WORK/$logfile.log" | head -65 || true
        tail -25 "$WORK/$logfile.log"
        return 1
    fi
    tail -3 "$WORK/$logfile.log"
}
echo "Building host shader compiler"
run_compiler host-config cmake -S "$SOURCE" -B "$WORK/host" "${common[@]}"
run_compiler host-build ninja -C "$WORK/host" -j 3 xenia-shader-cc
TOOL=$(find "$WORK/host" -type f -name xenia-shader-cc -print -quit)
test -x "$TOOL"
echo "Configuring Apple runtime"
run_compiler configure cmake -S "$SOURCE" -B "$OUT" "${common[@]}" \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_OSX_SYSROOT=iphoneos -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=26.0 -DXENIA_IOS_CRASH_REPORTER=OFF \
    -DX360IOS_BUNDLE_ID=com.xboxforge.play "-DXENIA_IOS_HOST_SHADER_COMPILER=$TOOL" \
    "-DCMAKE_OBJC_FLAGS=-include $HERE/prefix.h" "-DCMAKE_OBJCXX_FLAGS=-include $HERE/prefix.h" \
    "-DCMAKE_EXE_LINKER_FLAGS=-framework Foundation"
if [[ ${1:-} == libraries ]]; then
    echo "Building Metal, audio, kernel and file system libraries"
    run_compiler libraries ninja -C "$OUT" -j 3 -k 6 xenia-gpu-metal xenia-ui-ios xenia-kernel xenia-apu-sdl xenia-vfs xenia-hid-touch xenia-ui-metal
else
    run_compiler device ninja -C "$OUT" -j 3 -k 10 xenia-app
    bash Engine/framework.sh "$WORK" "$HERE"
fi
