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
        '[] {\n'
        '          const auto docs = std::filesystem::path(std::getenv("HOME")) / "Documents";\n'
        '          // Accept the folder next to the logs too.\n'
        '          for (const char* name : {"game", "FarCry3/game"}) {\n'
        '            std::error_code ec;\n'
        '            if (std::filesystem::exists(docs / name / "default.xex", ec)) return (docs / name).string();\n'
        '          }\n'
        '          return (docs / "game").string();\n'
        '        }());')
# Start a log in Documents before anything else runs, so early failures are visible in Files.
text += r'''
#if defined(__APPLE__) && TARGET_OS_IOS
#include <cstdio>
__attribute__((constructor)) static void StartBootLog() {
  const char* home = std::getenv("HOME");
  if (!home) return;
  const auto path = std::filesystem::path(home) / "Documents/boot-log.txt";
  if (!std::freopen(path.c_str(), "w", stderr)) return;
  std::freopen(path.c_str(), "a", stdout);
  std::setvbuf(stderr, nullptr, _IONBF, 0);
  std::setvbuf(stdout, nullptr, _IONBF, 0);
  std::fputs("boot: process started\n", stderr);
}
#endif
'''
replace('auto configured = TitleApp::OnConfigure(settings);', 'std::fputs("boot: configure\\n", stderr);\n    ' + 'auto configured = TitleApp::OnConfigure(settings);')
replace('auto res = TitleApp::OnTitleLaunch(title);', 'std::fputs("boot: title launch\\n", stderr);\n    ' + 'auto res = TitleApp::OnTitleLaunch(title);')
main.write_text(text)

plist = fc3 / "ios/Info.plist"
info = plistlib.loads(plist.read_bytes())
info["UIFileSharingEnabled"] = True
info["LSSupportsOpeningDocumentsInPlace"] = True
info.pop("CFBundleIcons", None)
info.pop("CFBundleIcons~ipad", None)
plist.write_bytes(plistlib.dumps(info))
