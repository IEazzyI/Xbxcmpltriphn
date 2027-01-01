#!/bin/bash
# Ad-hoc signed .ipa without any game assets. Re-sign it before installing.
set -euo pipefail
root=$PWD/work
fc3=$root/fc3
sdk=$fc3/build/ios-sdk-source/out/mac-arm64
mvk=$fc3/build/ios-vulkan/MoltenVK/MoltenVK/dynamic/MoltenVK.xcframework/ios-arm64/MoltenVK.framework
app=$root/stage/Payload/FarCry3Mobile.app
mkdir -p "$app/Frameworks" "$PWD/dist"
cp "$fc3/build/iphone-device/FarCry3Mobile.app/FarCry3Mobile" "$app/"
cp "$fc3/ios/Info.plist" "$app/"
cp "$fc3/ios/FarCry3.toml" "$fc3"/resources/gamecontrollerdb*.txt "$app/"
mkdir -p "$app/licenses"
cp "$fc3/build/ios-sdk-source/LICENSE" "$app/licenses/ReXGlue-LICENSE"
cp "$fc3/../spirv2air/LICENSE" "$app/licenses/spirv2air-LICENSE"
cp -R "$mvk" "$app/Frameworks/"
for m in rexbase rexppc rexkernel rexxam rexxbdm rexapp rexfilesystem rexhid rexapu rexui rexgpu \
         rexapu-sdl3 rexhid-sdl3 rexui-sdl3 rexgpu-xenos-vulkan SDL3.0; do
  cp "$sdk/lib$m.dylib" "$app/Frameworks/"
done
for lib in "$app/Frameworks/"*.dylib "$app/Frameworks/MoltenVK.framework"; do
  codesign --force --sign - "$lib"
done
codesign --force --sign - --entitlements "$fc3/ios/FarCry3.entitlements" "$app"
(cd "$root/stage" && zip -qr "$OLDPWD/dist/FarCry3-unsigned.ipa" Payload)
