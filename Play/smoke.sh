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
dir=$(xcrun simctl get_app_container "$device" "$id" data)
python3 - "$dir/Documents/Startup.ISO" <<'PY'
import pathlib,sys
pathlib.Path(sys.argv[1]).write_bytes(bytes(65536) + b'MICROSOFT*XBOX*MEDIA')
PY
xcrun simctl launch --stdout="$PWD/build/launch-stdout.txt" --stderr="$PWD/build/launch-stderr.txt" "$device" "$id" --test-library

for i in {1..120}; do
    if [[ -f "$dir/Documents/play.txt" ]]; then break; fi
    if grep -qE 'Fatal error|Precondition failed|Assertion failed' build/launch-stderr.txt; then break; fi
    sleep 1
done
cat "$dir/Documents/library-steps.txt" || true
if [[ ! -e "$dir/Documents/play.txt" ]]; then
    tail -40 build/launch-stderr.txt || true
    find "$dir/Documents" -type f | head -30 || true
    xcrun simctl spawn "$device" log show --last 2m --predicate 'process == "XboxForgePlay"' | tail -60 || true
    exit 1
fi
grep PASS "$dir/Documents/play.txt"
