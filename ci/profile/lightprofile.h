// Gives single player the game's own split-screen graphics settings, on a private clone of the
// game folder. The same edit as FarCry3Apple's tools/prepare-render-profile.py, made on the
// phone because the app does not carry the game.
#pragma once
#include <filesystem>

namespace fc3 {

// Returns `cache` when it holds the lighter copy, otherwise `game` unchanged.
std::filesystem::path LightProfile(const std::filesystem::path& game,
                                   const std::filesystem::path& cache);

}  // namespace fc3
