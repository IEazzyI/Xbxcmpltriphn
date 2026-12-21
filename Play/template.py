"""Make an unsigned, reinstallable template before signing the app."""
from pathlib import Path
import mmap
import plistlib
import struct
import sys
import zipfile

app, guest = map(Path, sys.argv[1:3])
capacity = 256 << 20
with guest.open("rb") as f, mmap.mmap(f.fileno(), 0, access=mmap.ACCESS_READ) as data:
    start = data.find(b"XBOXFORGE_SLOT_1")
    end = start + capacity
    if start < 32 or start % 16 or end > len(data) or data[:8] != bytes.fromhex("cffaedfe0c000001"):
        raise ValueError("Missing ARM64 section")
    slot = b"XFTEMPL1" + struct.pack("<II", start, len(data)-end) + data[:start] + data[end:]
    (app/"ForgeSlot.dat").write_bytes(slot)

prefix = "Payload/" + app.name + "/"
info = plistlib.loads((app/"Info.plist").read_bytes())
info["ForgeCPU"] = "HybridAOT"
fw = dict(CFBundlePackageType="FMWK", CFBundleName="ForgeGuest", CFBundleExecutable="ForgeGuest",
          CFBundleIdentifier=info["CFBundleIdentifier"]+".guest", CFBundleInfoDictionaryVersion="6.0")
for key in ("CFBundleSupportedPlatforms","MinimumOSVersion","CFBundleVersion","CFBundleShortVersionString"):
    fw[key] = info[key]
target = app/"ForgeBase.dat"
with zipfile.ZipFile(target, "w", zipfile.ZIP_DEFLATED, compresslevel=6, allowZip64=False) as z:
    for path in sorted(app.rglob("*")):
        if path == target or not path.is_file() or "_CodeSignature" in path.parts:
            continue
        if path.is_symlink() or path.suffix.lower() in (".ipa",".mobileprovision",".iso",".xex"):
            raise ValueError("Unexpected content in template")
        name = prefix + path.relative_to(app).as_posix()
        if path == app/"Info.plist":
            z.writestr(name, plistlib.dumps(info))
        else:
            z.write(path, name)
    z.writestr(prefix+"Frameworks/ForgeGuest.framework/Info.plist", plistlib.dumps(fw))
if target.stat().st_size >= 128 << 20:
    raise ValueError("App template exceeds memory budget")
print("PASS compact ARM64 slot",len(slot),"and clean IPA template",target.stat().st_size)
