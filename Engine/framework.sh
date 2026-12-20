#!/usr/bin/env bash
# Adapted from ibuhs/Xenith emulators/xbox360/build.sh (pinned in play.yml).
set -euo pipefail
WORK=$1
HERE=$2
ROOT="$HERE/../.."
BUILD="$WORK/build"
OUT="$WORK"
APP="$BUILD/bin/iOS/X360iOS.app"
test -x "$APP/X360iOS"
# The part: X360iOS's program without its main(), plus the glue, exporting only the class Xenith asks for.
GLUE=$WORK/glue; mkdir -p "$GLUE"
SDK=$(xcrun --sdk iphoneos --show-sdk-path)
# With the include paths and definitions of X360iOS's own library code, read from its build.
flags=$(awk '/^build src\/xenia\/ui\/ios\/CMakeFiles\/xenia-ui-ios.dir\/launcher\/ios_game_library_store.mm.o:/{f=1}
             f&&/^  (INCLUDES|DEFINES) = /{sub(/^  [A-Z]+ = /,""); print} f&&/^$/{exit}' "$BUILD/build.ninja" | tr '\n' ' ')
[ -n "$flags" ] || { echo "X360iOS's build no longer has ios_game_library_store.mm"; exit 1; }
eval "xcrun clang++ -c -std=gnu++20 -fblocks -O2 -arch arm64 -isysroot \"\$SDK\" -miphoneos-version-min=26.0 \
  $flags -I \"\$ROOT/emulators\" -I \"\$WORK/source/third_party/SDL3/include\" \"\$WORK/XenithXbox360.mm\" -o \"\$GLUE/XenithXbox360.o\""
LINK=$(ninja -C "$BUILD" -t commands bin/iOS/X360iOS.app/X360iOS | tail -1)
python3 "$HERE/relink.py" "$LINK" "$GLUE/XenithXbox360.o" "$GLUE/XenithXbox360" > "$GLUE/link.sh"
(cd "$BUILD" && bash "$GLUE/link.sh") > "$GLUE/link.log" 2>&1 || { tail -20 "$GLUE/link.log"; exit 1; }

FW=$OUT/XenithXbox360.framework
rm -rf "$FW"; mkdir -p "$FW"
cp "$GLUE/XenithXbox360" "$FW/XenithXbox360"
# X360iOS's texts, data and notices; not its program, signature, app icons (Assets.car holds only those and a few
# pictures it looks up in the app's own bundle) or app extensions.
for item in "$APP"/*; do
  case $(basename "$item") in
    X360iOS|Info.plist|_CodeSignature|embedded.mobileprovision|Frameworks|PlugIns|Extensions|Metadata.appintents|AppIcon*|Assets.car) ;;
    *) cp -cRp "$item" "$FW/";;
  esac
done
version=$(plutil -extract CFBundleShortVersionString raw "$APP/Info.plist")
cat > "$FW/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>XenithXbox360</string>
  <key>CFBundleIdentifier</key><string>com.xboxforge.play.core</string>
  <key>CFBundleName</key><string>Xbox 360</string>
  <key>CFBundleDisplayName</key><string>Xenith</string>
  <key>CFBundlePackageType</key><string>FMWK</string>
  <key>CFBundleShortVersionString</key><string>$version</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>MinimumOSVersion</key><string>26.0</string>
  <key>CFBundleSupportedPlatforms</key><array><string>iPhoneOS</string></array>
</dict>
</plist>
PLIST
echo "Xbox 360 part: $(du -sh "$FW" | cut -f1)"
