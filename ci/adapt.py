"""Make the upstream app read the game from the iPhone's Documents folder."""
from pathlib import Path
import plistlib
import subprocess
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
        'fc3::LightProfile([] {\n'
        '          const auto docs = std::filesystem::path(std::getenv("HOME")) / "Documents";\n'
        '          // Accept the folder next to the logs too.\n'
        '          for (const char* name : {"game", "FarCry3/game"}) {\n'
        '            std::error_code ec;\n'
        '            if (std::filesystem::exists(docs / name / "default.xex", ec)) return (docs / name).string();\n'
        '          }\n'
        '          return (docs / "game").string();\n'
        '        }(), std::filesystem::path(std::getenv("HOME")) / "Library/Application Support/FarCry3Light")\n'
        '        .string());')
# Start a log in Documents before anything else runs, so early failures are visible in Files.
text += r'''
#if defined(__APPLE__) && TARGET_OS_IOS
#include <cstdio>
__attribute__((constructor)) static void StartBootLog() {
  // One FC3_PRESENT line per frame in the game log: where the time goes.
  setenv("FC3_FRAME_TIMES", "1", 0);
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
replace('auto res = TitleApp::OnTitleLaunch(title);', 'std::fputs("boot: title launch\\n", stderr);\n    ' + 'auto res = TitleApp::OnTitleLaunch(title);\n'
        '#if TARGET_OS_IOS\n    if (res) FC3_StartTouchPad();\n#endif')
replace('class CreditDialog final', 'extern "C" void FC3_StartTouchPad();\n\nclass CreditDialog final')
# No credit line drawn over the game; the author is named in this repository's README.
replace('GetUI().AddDialog(std::make_unique<CreditDialog>());', '')
# The game's lighter split-screen graphics, on a clone of the game folder (ci/profile).
text = '#include "lightprofile.h"\n' + text
main.write_text(text)

# On-screen controls for when no controller is connected.
touchpad = Path(__file__).resolve().parent / "touchpad/touchpad.mm"
with open(fc3 / "ios/CMakeLists.txt", "a") as cmake:
    cmake.write(f'''
target_sources(FarCry3Mobile PRIVATE "{touchpad}")
set_source_files_properties("{touchpad}" PROPERTIES COMPILE_OPTIONS -fobjc-arc)
target_link_libraries(FarCry3Mobile PRIVATE "-framework UIKit" "-framework GameController" "-framework QuartzCore"
  "-framework CoreGraphics" "-framework Foundation")
''')
profile = Path(__file__).resolve().parent / "profile"
with open(fc3 / "ios/CMakeLists.txt", "a") as cmake:
    cmake.write(f'''
set(FC3_XZ "{fc3.resolve().parent / "xz"}")
add_subdirectory("{profile}" fc3profile EXCLUDE_FROM_ALL)
target_link_libraries(FarCry3Mobile PRIVATE fc3profile)
''')
# Switchable internal resolution (ci/lowres.py, ci/profile).
subprocess.run([sys.executable, str(Path(__file__).resolve().parent / "lowres.py"),
                str(fc3 / "generated/default")], check=True)

# The screen pad and a controller plugged in later must both drive player one.
toml = fc3 / "ios/FarCry3.toml"
settings = toml.read_text()
# Show a late frame at once instead of at the next 16 ms tick (ci/perf.py keeps the 31 fps cap).
for old, new in (("vblank_rate = 62.0\n", "vblank_rate = 62.0\nvsync = false\n"),
                 ("[gpu.vulkan]\n", "[gpu.vulkan]\nallow_present_mode_immediate = false\n")):
    if settings.count(old) != 1:
        sys.exit(f"adapt.py: FarCry3.toml has no {old!r}")
    settings = settings.replace(old, new)
# Less work for the GPU: the title's own texture filtering instead of forced 4x, and 8 bit
# gamma render targets instead of 16 bit.
for old, new in (("vsync = false\n", "vsync = false\nanisotropic_override = -1\n"),
                 ("[gpu.xenos]\n", "[gpu.xenos]\ngamma_render_target_as_unorm16 = false\n")):
    if settings.count(old) != 1:
        sys.exit(f"adapt.py: FarCry3.toml has no {old!r}")
    settings = settings.replace(old, new)
toml.write_text(settings + "\n[hid]\nshared_pads = true\n")

plist = fc3 / "ios/Info.plist"
info = plistlib.loads(plist.read_bytes())
info["UIFileSharingEnabled"] = True
# iOS Game Mode: the game gets priority for the processor and graphics.
info["LSApplicationCategoryType"] = "public.app-category.action-games"
info["LSSupportsGameMode"] = True
info["GCSupportsGameMode"] = True
info["LSSupportsOpeningDocumentsInPlace"] = True
info.pop("CFBundleIcons", None)
info.pop("CFBundleIcons~ipad", None)
plist.write_bytes(plistlib.dumps(info))
