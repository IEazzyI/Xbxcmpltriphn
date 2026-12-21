#!/bin/bash
set -euo pipefail
export REXSDK="$PWD/SDK"
python3 Tests/fixture.py build/samples
python3 Tests/check.py
for sample in Sum Vector; do
  dir="build/samples/$sample"
  bash "$dir/build.sh" macosx
  xcrun clang++ -std=c++23 -DNDEBUG -I"$dir" -I"$REXSDK/include" -I"$REXSDK/thirdparty/simde" Tests/run.cpp "$dir/libPower-macosx.a" -o "$dir/test"
  if [ "$sample" = Sum ]; then
    "$dir/test"
    bash "$dir/build.sh" iphoneos
    xcrun lipo -verify_arch arm64 "$dir/libPower-iphoneos.a"
  else
    "$dir/test" vector
  fi
done
