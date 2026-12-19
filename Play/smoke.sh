#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
id=com.xboxforge.play
device=$(xcrun simctl list devices available -j | python3 -c '
import json,sys
devices=json.load(sys.stdin)["devices"]
print(next(d["udid"] for k in sorted(devices,reverse=True) if "iOS-" in k and int(k.split("iOS-")[1].split("-")[0])>=26 for d in devices[k] if d["name"].startswith("iPhone")))')
xcrun simctl boot "$device"
xcrun simctl bootstatus "$device" -b
xcrun simctl install "$device" build/play-iphonesimulator/Payload/XboxForgePlay.app
xcrun simctl launch "$device" "$id" --test-library
dir=$(xcrun simctl get_app_container "$device" "$id" data)
for i in {1..60}; do
    if [[ -f "$dir/Documents/play.txt" ]]; then break; fi
    sleep 1
done
if [[ ! -e "$dir/Documents/play.txt" ]]; then
    xcrun simctl spawn "$device" log show --last 2m --predicate 'process == "XboxForgePlay"' | tail -60 || true
    exit 1
fi
grep PASS "$dir/Documents/play.txt"
