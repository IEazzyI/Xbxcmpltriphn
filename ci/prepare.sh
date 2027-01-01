#!/bin/bash
# Clone the pinned upstream sources. Nothing from them is stored in this repository.
set -euo pipefail
FC3_REV=8ea59d291406381c924b251c9696a77e2ee0d2e1
SDK_REV=0834472ee354e10b90555019c89a921dc14369f0
mkdir -p work && cd work

git init -q fc3
git -C fc3 fetch -q --depth 1 https://github.com/SrishantKumar/FarCry3Apple.git "$FC3_REV"
git -C fc3 checkout -q FETCH_HEAD

git clone -q --depth 1 --branch v0.13.1 https://github.com/rexglue/rexglue-sdk.git sdk
test "$(git -C sdk rev-parse HEAD)" = "$SDK_REV"
git -C sdk submodule update --init --depth 1 --jobs 4
# Reads and writes the game's LZMA entries (ci/profile).
git clone -q --depth 1 --branch v5.8.1 https://github.com/tukaani-project/xz.git xz
bash ../ci/ffmpeg.sh

# Unpatched copy for the code generator that runs on the Mac itself.
cp -R sdk sdk-host
for patch in fc3/tools/rexglue-0.13.1-*.patch fc3/ios/rexglue-ios.patch; do
  git -C sdk apply "$PWD/$patch"
done

# The older Xcode on the macos-15 runner rejects std::size() of a reference's member.
for sdk in sdk sdk-host; do
  crypt=$sdk/src/kernel/xboxkrnl/xboxkrnl_crypt.cpp
  test "$(grep -c 'std::size(title.words)>' "$crypt")" = 2
  sed -i.bak 's/std::size(title.words)>/std::extent_v<decltype(title.words)>>/' "$crypt"
done

# REX_PLATFORM_MAC is also true on iPhone, where the video driver is UIKit, not Cocoa.
ui=sdk/src/ui/sdl3/sdl3_ui_driver.cpp
test "$(grep -c 'driver = "cocoa";' "$ui")" = 1
sed -i.bak 's/driver = "cocoa";/driver = TARGET_OS_IOS ? "uikit" : "cocoa";/' "$ui"

# No GPU work while the app is in the background.
python3 ../ci/gpu_gate.py sdk
# iOS has no ucontext fiber switching.
python3 ../ci/fiber.py sdk
# Keep the game on the fast cores.
python3 ../ci/perf.py sdk
# Skip re-decoding textures that did not change.
python3 ../ci/texskip.py sdk
# Temporary: what costs the most in a heavy frame.
python3 ../ci/diag.py sdk
# Guest memory uploads go ahead of the drawing (launcher switch).
python3 ../ci/hoist.py sdk
# Frame generation x2 and the test swap chain size (launcher switches).
python3 ../ci/framegen.py sdk
python3 ../ci/swapsize.py sdk
# Render passes cover only the rows that are drawn to.
python3 ../ci/area.py sdk
# A check that the game's shaders can be turned straight into Metal (BSD and MIT-style licences).
git init -q spirv2air
git -C spirv2air fetch -q --depth 1 https://github.com/xenios-jp/spirv2air.git b8075d8e5ed43f5f0f4c2554629226daffb13370
git -C spirv2air checkout -q FETCH_HEAD
git clone -q --depth 1 --branch vulkan-sdk-1.4.304.0 https://github.com/KhronosGroup/SPIRV-Headers.git spirv-headers
python3 ../ci/metalcheck.py sdk

curl -fL --retry 2 -o MoltenVK-ios.tar \
  https://github.com/KhronosGroup/MoltenVK/releases/download/v1.4.1/MoltenVK-ios.tar
mkdir -p fc3/build/ios-vulkan
tar xf MoltenVK-ios.tar -C fc3/build/ios-vulkan
rm MoltenVK-ios.tar
