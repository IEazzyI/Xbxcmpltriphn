#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
platform=${1:-iphoneos}
case "$platform" in
    iphoneos) target=arm64-apple-ios26.0 ;;
    iphonesimulator) target=arm64-apple-ios26.0-simulator ;;
    *) echo "Unsupported platform"; exit 2 ;;
esac
sdk=$(xcrun --sdk "$platform" --show-sdk-path)
base="build/play-$platform"
app="$base/Payload/XboxForgePlay.app"
mkdir -p "$base/Payload"
mkdir "$app"
python3 Play/dependencies.py header
cc=(xcrun --sdk "$platform" clang -target "$target" -isysroot "$sdk")
swift=(xcrun --sdk "$platform" swiftc -parse-as-library -target "$target" -sdk "$sdk")
player_sources=(Play/Library.swift Play/LocalFiles.swift Play/ForgeGame.swift)
if [[ "$platform" == iphoneos ]]; then
    python3 Play/dependencies.py stage "$app"
else
    python3 Play/dependencies.py simulator "$app"
    fw="$app/Frameworks/XenithXbox360.framework"
    mkdir -p "$fw"
    "${cc[@]}" -Ibuild/upstream -fobjc-arc -fmodules -dynamiclib Tests/PlayerFixture.m \
        -framework UIKit -framework Foundation -install_name @rpath/XenithXbox360.framework/XenithXbox360 \
        -o "$fw/XenithXbox360"
    cat > "$fw/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>com.xboxforge.play.fixture</string>
<key>CFBundleExecutable</key><string>XenithXbox360</string>
<key>CFBundlePackageType</key><string>FMWK</string>
<key>CFBundleVersion</key><string>1</string>
</dict></plist>
PLIST
    codesign --force -s - "$fw"
    player_sources+=(Tests/PlayerCheck.swift)
fi

# The lab runner remains a separate unsigned ARM64 template.
"${cc[@]}" -c Runtime/Slot.s -o "$base/Slot.o"
"${swift[@]}" -O -import-objc-header Runtime/Entry.h Runtime/Runner.swift "$base/Slot.o" \
    -Xlinker -no_adhoc_codesign -o "$app/Runner.dat"
chmod 644 "$app/Runner.dat"

# Build-time AOT: the same portable compiler generates the native Pulse entry.
clang++ -std=c++17 -O2 -c Core/Graph.cpp -o "$base/host.o"
swiftc -import-objc-header Core/Forge.h Core/*.swift Tools/main.swift "$base/host.o" -lc++ -o "$base/codegen"
"$base/codegen" "$app/Runner.dat" "$base/Pulse.ipa"
"${cc[@]}" -c build/pulse.s -o "$base/Pulse.o"
"${cc[@]}" -std=c++17 -O2 -c Core/Graph.cpp -o "$base/Graph.o"
"${cc[@]}" -std=c++20 -O2 -c Play/LocalPowerPC.cpp -o "$base/LocalPowerPC.o"
"${cc[@]}" -std=c++20 -O2 -c Play/StaticPackage.cpp -o "$base/StaticPackage.o"
"${cc[@]}" -O2 -Ibuild/upstream -fobjc-arc -fmodules -c Play/Bridge.m -o "$base/Bridge.o"
"${swift[@]}" -O -D FORGE_PLAY -import-objc-header Play/Bridge.h App/*.swift Core/*.swift \
    Runtime/Runner.swift "${player_sources[@]}" "$base/Graph.o" "$base/Bridge.o" "$base/LocalPowerPC.o" "$base/Pulse.o" "$base/StaticPackage.o" -lz \
    -lc++ -Xlinker -rpath -Xlinker @executable_path/Frameworks -o "$app/XboxForgePlay"
cp Play/Profiles.json "$app/"
"${cc[@]}" -dynamiclib Play/GuestSlot.s -Xlinker -no_adhoc_codesign -install_name @rpath/ForgeGuest.framework/ForgeGuest -o "$base/ForgeGuest"
python3 Play/template.py "$app" "$base/ForgeGuest"
plutil -lint "$app/Info.plist"
if [[ "$platform" == iphoneos ]]; then
    python3 Play/dependencies.py finish "$app"
    (cd "$base" && zip -qry XboxForge-NoJIT.ipa Payload && unzip -tq XboxForge-NoJIT.ipa)
else
    codesign --force -s - "$app"
fi
