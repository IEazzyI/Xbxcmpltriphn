// Applies the launcher's graphics choices to the game's own render configuration, on a private
// clone of the game folder. The idea of the edit is FarCry3Apple's tools/prepare-render-profile.py,
// done on the phone because the app does not carry the game.
#pragma once
#include <filesystem>
#include <map>
#include <string>
#include <vector>

namespace fc3 {

// One attribute of the single player quality entry.
struct Option {
  std::string name;                 // for example "ShadowQuality"
  std::vector<std::string> values;  // what the game's files offer
  std::string original;             // single player
  std::string split;                // split screen, the game's lighter set
};

// Empty when the game folder cannot be read.
std::vector<Option> ReadOptions(const std::filesystem::path& game);

// Returns `cache` when it holds a copy with these choices, otherwise `game` unchanged.
// `shadow_divisor` shrinks the shadow maps (1, 2 or 4).
std::filesystem::path ApplyProfile(const std::filesystem::path& game,
                                   const std::filesystem::path& cache,
                                   const std::map<std::string, std::string>& choices,
                                   int shadow_divisor);

}  // namespace fc3
