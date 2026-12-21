#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
REV=0a5135fadf3befbf7782a7417cef68c730c5b443
SDK="${REXSDK:-$PWD/.sdk}"
if [ ! -d "$SDK/.git" ]; then
  git init -q "$SDK"
  git -C "$SDK" remote add origin https://github.com/rexglue/rexglue-sdk.git
  git -C "$SDK" fetch -q --depth=1 origin "$REV"
  git -C "$SDK" checkout -q --detach FETCH_HEAD
  git -C "$SDK" submodule update --init --depth 1 thirdparty/simde
fi
test "$(git -C "$SDK" rev-parse HEAD)" = "$REV"
kind="${1:-iphoneos}"
case "$kind" in
iphoneos) target=arm64-apple-ios18.0 ;;
macosx) target=arm64-apple-macos15.0 ;;
*) exit 2 ;;
esac
dst="objects/$kind"
mkdir -p "$dst"
sdkpath=$(xcrun --sdk "$kind" --show-sdk-path)
cxx=$(xcrun --sdk "$kind" -f clang++)
for src in Module.cpp units/*.cpp; do
  "$cxx" -target "$target" -isysroot "$sdkpath" -std=c++23 -I. -I"$SDK/include" -I"$SDK/thirdparty/simde" -fno-strict-aliasing -fwrapv -O2 -DNDEBUG -c "$src" -o "$dst/$(basename "$src").o"
done
xcrun libtool -static -o "libPower-$kind.a" "$dst"/*.o
