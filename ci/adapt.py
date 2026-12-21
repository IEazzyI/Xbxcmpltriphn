"""Make the upstream app read the game from the iPhone's Documents folder."""
from pathlib import Path
import plistlib
import sys

fc3 = Path(sys.argv[1])
main = fc3 / "src/main.cpp"
text = main.read_text()

def replace(old, new):
    global text
    if text.count(old) != 1:
        sys.exit(f"Upstream main.cpp changed, not found: {old}")
    text = text.replace(old, new)

replace('std::filesystem::path(home) / "Library/Application Support/FarCry3";',
        'std::filesystem::path(home) / "Documents/FarCry3";')
replace('(resources / "game-performance").string());',
        '(std::filesystem::path(std::getenv("HOME")) / "Documents/game").string());')
main.write_text(text)

plist = fc3 / "ios/Info.plist"
info = plistlib.loads(plist.read_bytes())
info["UIFileSharingEnabled"] = True
info["LSSupportsOpeningDocumentsInPlace"] = True
info.pop("CFBundleIcons", None)
info.pop("CFBundleIcons~ipad", None)
plist.write_bytes(plistlib.dumps(info))
