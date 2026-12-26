// The sound of the opening film. The title's own playback of it is silent here, so the sound is
// taken from the player's game files and played beside the film (ci/adapt.py).
#pragma once
#include <filesystem>

namespace fc3 {

// Writes 48 kHz stereo 16 bit PCM to `output`: the music of the film and, if `voice` is 0..6,
// that voice track. Does nothing when `output` already holds this. False if there is no sound.
bool PrepareOpening(const std::filesystem::path& game, const std::filesystem::path& output,
                    int voice);

}  // namespace fc3
