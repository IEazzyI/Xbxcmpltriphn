#!/bin/bash
set -euo pipefail
app=build/Payload/XEXExtractor.app
mkdir -p "$app" dist
xcrun --sdk iphoneos swiftc -O -swift-version 5 -parse-as-library -target arm64-apple-ios17.0 \
  extractor/XDVDFS.swift extractor/App.swift -o "$app/XEXExtractor"
python3 - "$app/Info.plist" <<'PY'
import plistlib, sys
plistlib.dump({
    "CFBundleName": "XEX Extractor", "CFBundleDisplayName": "XEX Extractor",
    "CFBundleExecutable": "XEXExtractor", "CFBundleIdentifier": "local.eazzy.xexextractor",
    "CFBundlePackageType": "APPL", "CFBundleVersion": "1", "CFBundleShortVersionString": "1.0",
    "CFBundleSupportedPlatforms": ["iPhoneOS"], "MinimumOSVersion": "17.0",
    "UIDeviceFamily": [1, 2], "LSRequiresIPhoneOS": True, "UILaunchScreen": {},
    "UIFileSharingEnabled": True, "LSSupportsOpeningDocumentsInPlace": True,
}, open(sys.argv[1], "wb"))
PY
codesign --force --sign - "$app"
(cd build && zip -qr ../dist/XEXExtractor-unsigned.ipa Payload)
