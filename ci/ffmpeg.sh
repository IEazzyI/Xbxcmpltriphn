#!/bin/bash
# The two Bink audio decoders and the Bink reader from FFmpeg (LGPL 2.1), for the sound of the
# opening film (ci/profile/opening.cpp). Run from the work directory.
set -euo pipefail
git clone -q --depth 1 --branch n7.1.1 https://github.com/FFmpeg/FFmpeg.git ffmpeg-src
test "$(git -C ffmpeg-src rev-parse HEAD)" = db69d06eeeab4f46da15030a80d539efb4503ca8
prefix="$PWD/ffmpeg-ios"
sdk="$(xcrun --sdk iphoneos --show-sdk-path)"
mkdir ffmpeg-build && cd ffmpeg-build
../ffmpeg-src/configure --prefix="$prefix" --enable-cross-compile --target-os=darwin --arch=arm64 \
  --cc="$(xcrun --sdk iphoneos -f clang)" --sysroot="$sdk" \
  --extra-cflags="-arch arm64 -miphoneos-version-min=18.0" \
  --extra-ldflags="-arch arm64 -miphoneos-version-min=18.0" \
  --disable-everything --disable-autodetect --disable-programs --disable-doc --disable-network \
  --disable-avdevice --disable-avfilter --disable-swscale --disable-swresample --disable-postproc \
  --enable-demuxer=bink --enable-decoder=binkaudio_dct,binkaudio_rdft --enable-protocol=file \
  > configure.log 2>&1 || { tail -30 configure.log ffbuild/config.log; exit 1; }
make -j"$(sysctl -n hw.ncpu)" install > make.log 2>&1 || { tail -40 make.log; exit 1; }
