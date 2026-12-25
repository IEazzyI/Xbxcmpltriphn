#pragma once
#include <filesystem>

namespace fc3 {

// Shows the settings screen and returns when "Play" is pressed. The result is the game folder to
// load: `game`, or `cache` holding a copy with the chosen graphics. Settings of the emulator are
// written to `overrides`.
std::filesystem::path Launch(const std::filesystem::path& game, const std::filesystem::path& cache,
                             const std::filesystem::path& overrides);

}  // namespace fc3
