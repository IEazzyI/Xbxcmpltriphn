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
# The launcher runs here: it shows the settings screen and returns the folder to load.
replace('return settings.SetText(rex::SettingLayer::kTitle, "title.game_root", (resources / "game-performance").string());',
        'const std::filesystem::path home = std::getenv("HOME");\n'
        '    // Accept the game folder next to the logs too.\n'
        '    std::filesystem::path game = home / "Documents/game";\n'
        '    for (const char* name : {"Documents/game", "Documents/FarCry3/game"}) {\n'
        '      std::error_code ec;\n'
        '      if (std::filesystem::exists(home / name / "default.xex", ec)) {\n'
        '        game = home / name;\n'
        '        break;\n'
        '      }\n'
        '    }\n'
        '    const auto support = home / "Library/Application Support";\n'
        '    const auto overrides = support / "fc3-launcher.toml";\n'
        '    const auto chosen = fc3::Launch(game, support / "FarCry3Light", overrides);\n'
        '    if (std::error_code ec; std::filesystem::exists(overrides, ec)) {\n'
        '      if (auto loaded = settings.Load(overrides, rex::SettingLayer::kTitle); !loaded) return loaded;\n'
        '    }\n'
        '    return settings.SetText(rex::SettingLayer::kTitle, "title.game_root", chosen.string());')
# Start a log in Documents before anything else runs, so early failures are visible in Files.
text += r'''
#if defined(__APPLE__) && TARGET_OS_IOS
#include <cstdio>
#include <cstring>
__attribute__((constructor)) static void StartBootLog() {
  // One FC3_PRESENT line per frame in the game log: where the time goes.
  setenv("FC3_FRAME_TIMES", "1", 0);
  const char* home = std::getenv("HOME");
  if (!home) return;
  const auto path = std::filesystem::path(home) / "Documents/boot-log.txt";
  // The log of the last launch that reached the game is kept as boot-log-game.txt (and the one
  // before as boot-log-game-prev.txt): opening the app to fetch logs must not wipe it.
  const std::string current = path.string();
  const std::string stem = current.substr(0, current.size() - 4);
  bool played = false;
  if (std::FILE* last = std::fopen(current.c_str(), "r")) {
    char line[256];
    while (!played && std::fgets(line, sizeof line, last)) {
      played = std::strncmp(line, "boot: title launch", 18) == 0;
    }
    std::fclose(last);
  }
  if (played) {
    std::rename((stem + "-game.txt").c_str(), (stem + "-game-prev.txt").c_str());
    std::rename(current.c_str(), (stem + "-game.txt").c_str());
  }
  // Both streams append, so neither writes over what the other wrote.
  if (std::FILE* empty = std::fopen(current.c_str(), "w")) std::fclose(empty);
  if (!std::freopen(path.c_str(), "a", stderr)) return;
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
# The settings screen (ci/profile).
text = '#include "launcher.h"\n' + text
main.write_text(text)

# On-screen controls for when no controller is connected.
touchpad = Path(__file__).resolve().parent / "touchpad/touchpad.mm"
with open(fc3 / "ios/CMakeLists.txt", "a") as cmake:
    cmake.write(f'''
target_sources(FarCry3Mobile PRIVATE "{touchpad}")
set_source_files_properties("{touchpad}" PROPERTIES COMPILE_OPTIONS -fobjc-arc)
target_link_libraries(FarCry3Mobile PRIVATE "-framework UIKit" "-framework GameController" "-framework QuartzCore"
  "-framework CoreGraphics" "-framework Foundation" "-framework Metal")
''')
profile = Path(__file__).resolve().parent / "profile"
with open(fc3 / "ios/CMakeLists.txt", "a") as cmake:
    cmake.write(f'''
set(FC3_XZ "{fc3.resolve().parent / "xz"}")
set(FC3_FFMPEG_DIR "{fc3.resolve().parent / "ffmpeg-ios"}")
add_subdirectory("{profile}" fc3profile EXCLUDE_FROM_ALL)
target_link_libraries(FarCry3Mobile PRIVATE fc3profile)
''')
# Internal resolution chosen in the launcher (ci/lowres.py).
subprocess.run([sys.executable, str(Path(__file__).resolve().parent / "lowres.py"),
                str(fc3 / "generated/default")], check=True)

# The sound of the opening film: upstream puts a file cut from the disc into the app. Here the
# phone cuts it from the player's own files (ci/profile/opening.cpp) and names it in FC3_OPENING.
opening = fc3 / "src/opening_audio.cpp"
sound = opening.read_text()
for old, new in (('auto path = BundleResources() / "opening-en.pcm";',
                  'const char* chosen = std::getenv("FC3_OPENING");\n'
                  '      if (!chosen) return;\n'
                  '      const std::string path = chosen;\n'
                  '      std::fprintf(stderr, "intro: the film is playing, sound from %s\\n", chosen);'),
                 ('#include <array>\n', '#include <array>\n#include <cstdlib>\n#include <string>\n')):
    if sound.count(old) != 1:
        sys.exit(f"adapt.py: opening_audio.cpp has no {old!r}")
    sound = sound.replace(old, new)
opening.write_text(sound)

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
# 120 Hz steps, so generated frames can be placed half way between the real ones.
info["CADisableMinimumFrameDurationOnPhone"] = True
# iOS Game Mode: the game gets priority for the processor and graphics.
info["LSApplicationCategoryType"] = "public.app-category.action-games"
info["LSSupportsGameMode"] = True
info["GCSupportsGameMode"] = True
info["LSSupportsOpeningDocumentsInPlace"] = True
info.pop("CFBundleIcons", None)
info.pop("CFBundleIcons~ipad", None)
plist.write_bytes(plistlib.dumps(info))

# The converter used to check the shaders against Metal.
work = fc3.resolve().parent
check = Path(__file__).resolve().parent / "metalcheck/metalcheck.mm"
with open(fc3 / "ios/CMakeLists.txt", "a") as cmake:
    cmake.write(f"""
set(SPIRV2AIR_SPIRV_HEADERS_DIR "{work}/spirv-headers/include")
include("{work}/spirv2air/cmake/spirv2air.cmake")
target_sources(FarCry3Mobile PRIVATE "{check}")
set_source_files_properties("{check}" PROPERTIES COMPILE_OPTIONS -fobjc-arc)
target_link_libraries(FarCry3Mobile PRIVATE spirv2air)
""")
