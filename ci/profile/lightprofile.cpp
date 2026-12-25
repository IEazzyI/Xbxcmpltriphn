#include "lightprofile.h"

#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <fstream>
#include <regex>
#include <stdexcept>
#include <string>
#include <vector>

#include <strings.h>

#include <lzma.h>

#if defined(__APPLE__)
#include <sys/clonefile.h>
#endif

namespace fc3 {
namespace {

namespace fs = std::filesystem;
using Bytes = std::vector<uint8_t>;

// Dunia CRC64 of engine\settings\defaultrenderconfig.xml.
constexpr uint64_t kRenderConfig = 0x9B0BAE4645EFEAF5ull;
constexpr const char* kArchives[] = {"startup", "common", "common_2"};

// A folder of this name next to the logs turns an experiment on.
bool Switch(const char* name) {
  const char* home = std::getenv("HOME");
  std::error_code ignored;
  return home && (fs::exists(fs::path(home) / "Documents" / name, ignored) ||
                  fs::exists(fs::path(home) / "Documents/FarCry3" / name, ignored));
}

void Require(bool ok, const char* what) {
  if (!ok) throw std::runtime_error(what);
}

Bytes Read(const fs::path& path, uint64_t offset, uint64_t size) {
  std::ifstream stream(path, std::ios::binary);
  Bytes data(size);
  stream.seekg(static_cast<std::streamoff>(offset));
  stream.read(reinterpret_cast<char*>(data.data()), static_cast<std::streamsize>(size));
  Require(stream.good(), "cannot read an archive");
  return data;
}

uint32_t Big(const Bytes& b, size_t at) {
  return uint32_t(b[at]) << 24 | uint32_t(b[at + 1]) << 16 | uint32_t(b[at + 2]) << 8 | b[at + 3];
}

void PutBig(Bytes& b, size_t at, uint32_t v) {
  for (int i = 0; i < 4; ++i) b[at + i] = uint8_t(v >> (24 - 8 * i));
}

// Halves the shadow map sizes of one ShadowQuality entry.
void HalveShadowMaps(std::string& xml, const std::string& id) {
  const size_t begin = xml.find("<ShadowQuality>"), end = xml.find("</ShadowQuality>");
  if (begin == std::string::npos || end == std::string::npos) return;
  std::smatch entry;
  const std::string section = xml.substr(begin, end - begin);
  if (!std::regex_search(section, entry, std::regex("<quality\\s+id=\"" + id + "\"[^>]*>"))) return;
  std::string tag = entry.str(), result;
  const std::regex size(R"rx((\w*(?:MapSize|Resolution)\w*=")(\d+)("))rx", std::regex::icase);
  size_t last = 0;
  for (std::sregex_iterator it(tag.begin(), tag.end(), size), none; it != none; ++it) {
    const unsigned long value = std::stoul((*it)[2].str());
    result += tag.substr(last, it->position() - last) + (*it)[1].str() +
              std::to_string(value >= 512 ? value / 2 : value) + (*it)[3].str();
    last = it->position() + it->length();
  }
  result += tag.substr(last);
  std::fprintf(stderr, "profile: shadows %s\n", result.c_str());
  xml.replace(begin + entry.position(), tag.size(), result);
}

// The entry is a zero byte, the LZMA properties and dictionary size, then a raw LZMA1 stream.
Bytes Lighten(const Bytes& payload, size_t unpacked_size, size_t& new_size) {
  Require(payload.size() >= 6 && payload[0] == 0, "unknown compression header");
  lzma_options_lzma options;
  Require(!lzma_lzma_preset(&options, 6), "no lzma preset");
  options.lc = payload[1] % 9;
  options.lp = payload[1] / 9 % 5;
  options.pb = payload[1] / 45;
  options.dict_size = uint32_t(payload[2]) | uint32_t(payload[3]) << 8 |
                      uint32_t(payload[4]) << 16 | uint32_t(payload[5]) << 24;
  lzma_filter filters[] = {{LZMA_FILTER_LZMA1, &options}, {LZMA_VLI_UNKNOWN, nullptr}};

  std::string xml(unpacked_size, '\0');
  lzma_stream decoder = LZMA_STREAM_INIT;
  Require(lzma_raw_decoder(&decoder, filters) == LZMA_OK, "cannot start decoding");
  decoder.next_in = payload.data() + 6;
  decoder.avail_in = payload.size() - 6;
  decoder.next_out = reinterpret_cast<uint8_t*>(xml.data());
  decoder.avail_out = xml.size();
  const lzma_ret decoded = lzma_code(&decoder, LZMA_RUN);
  const size_t produced = decoder.total_out;
  lzma_end(&decoder);
  Require((decoded == LZMA_OK || decoded == LZMA_STREAM_END) && produced == unpacked_size,
          "cannot decode the render configuration");

  const std::regex single(R"rx(<quality\s+id="xenon"(?=\s+ResolutionX=)[^>]*?/>)rx");
  const std::regex split(R"rx(<quality\s+id="xenon_splitscreen"(?=\s+ResolutionX=)[^>]*?/>)rx");
  std::smatch light, full, shadows;
  // Kept for tuning: which shadow settings this game has.
  const std::regex section(R"rx(<ShadowQuality>[\s\S]*?</ShadowQuality>)rx");
  if (std::regex_search(xml, shadows, section)) {
    std::fprintf(stderr, "profile: %s\n", shadows.str().c_str());
  }
  Require(std::regex_search(xml, light, split), "no split-screen profile");
  Require(std::regex_search(xml, full, single), "no single-player profile");
  std::string replacement = light.str();
  replacement.replace(replacement.find("\"xenon_splitscreen\""), 19, "\"xenon\"");
  // Split screen turns shadows off; keep them, in the cheapest form the game offers.
  std::string shadow;
  if (!Switch("noshadows")) {
    const bool cheap =
        std::regex_search(shadows.empty() ? std::string() : shadows.str(),
                          std::regex(R"rx(<quality\s+id="xenon_multiplayer")rx"));
    shadow = cheap ? "xenon_multiplayer" : "xenon";
    replacement = std::regex_replace(replacement, std::regex(R"rx(ShadowQuality="off")rx"),
                                     "ShadowQuality=\"" + shadow + "\"");
  }
  std::fprintf(stderr, "profile: was %s\nprofile: now %s\n", full.str().c_str(),
               replacement.c_str());
  xml = full.prefix().str() + replacement + full.suffix().str();
  if (!shadow.empty()) HalveShadowMaps(xml, shadow);
  new_size = xml.size();

  Bytes packed(payload.begin(), payload.begin() + 6);
  packed.resize(6 + xml.size() * 2 + 1024);
  size_t position = 6;
  Require(lzma_raw_buffer_encode(filters, nullptr, reinterpret_cast<const uint8_t*>(xml.data()),
                                 xml.size(), packed.data(), &position, packed.size()) == LZMA_OK,
          "cannot encode the render configuration");
  packed.resize(position);
  return packed;
}

// iPhone file names are case sensitive; the game's own lookups are not.
fs::path Find(const fs::path& dir, const std::string& name) {
  for (const auto& entry : fs::directory_iterator(dir)) {
    if (strcasecmp(entry.path().filename().c_str(), name.c_str()) == 0) return entry.path();
  }
  throw std::runtime_error("missing " + name);
}

void Patch(const fs::path& dir, const std::string& name) {
  const fs::path fat = Find(dir, name + ".fat"), dat = Find(dir, name + ".dat");
  Bytes index = Read(fat, 0, fs::file_size(fat));
  Require(index.size() >= 24, "short index");
  const size_t count = uint32_t(index[20]) | uint32_t(index[21]) << 8 |
                       uint32_t(index[22]) << 16 | uint32_t(index[23]) << 24;
  Require(24 + count * 20 <= index.size(), "truncated index");
  for (size_t i = 0; i < count; ++i) {
    const size_t at = 24 + i * 20;
    if ((uint64_t(Big(index, at)) << 32 | Big(index, at + 4)) != kRenderConfig) continue;
    const uint32_t size = Big(index, at + 8), high = Big(index, at + 12),
                   low = Big(index, at + 16);
    Require((size & 3) == 0, "unexpected entry layout");
    size_t new_size = 0;
    const Bytes packed =
        Lighten(Read(dat, uint64_t(high) * 4 + (low >> 30), low & 0x3FFFFFFF), size >> 2, new_size);
    const uint64_t offset = fs::file_size(dat);
    std::ofstream out(dat, std::ios::binary | std::ios::app);
    out.write(reinterpret_cast<const char*>(packed.data()),
              static_cast<std::streamsize>(packed.size()));
    out.close();
    Require(out.good(), "cannot write an archive");
    PutBig(index, at + 8, uint32_t(new_size) << 2);
    PutBig(index, at + 12, uint32_t(offset >> 2));
    PutBig(index, at + 16, uint32_t(offset & 3) << 30 | uint32_t(packed.size()));
    std::ofstream table(fat, std::ios::binary | std::ios::trunc);
    table.write(reinterpret_cast<const char*>(index.data()),
                static_cast<std::streamsize>(index.size()));
    table.close();
    Require(table.good(), "cannot write an index");
    return;
  }
  throw std::runtime_error("no render configuration in an archive");
}

// A clone shares storage with the original until one of them is written.
void Clone(const fs::path& from, const fs::path& to) {
  fs::create_directories(to);
  for (const auto& entry : fs::directory_iterator(from)) {
    const fs::path target = to / entry.path().filename();
    if (entry.is_directory()) {
      Clone(entry.path(), target);
      continue;
    }
#if defined(__APPLE__)
    Require(clonefile(entry.path().c_str(), target.c_str(), 0) == 0, "cannot clone a game file");
#else
    fs::copy_file(entry.path(), target);
#endif
  }
}

// Changes when the game folder is replaced.
std::string Stamp(const fs::path& game) {
  std::string stamp = (Switch("noshadows") ? "2n " : "2 ") + game.string();
  for (const char* name : kArchives) {
    for (const char* extension : {".fat", ".dat"}) {
      stamp += " " + std::to_string(fs::file_size(Find(game, std::string(name) + extension)));
    }
  }
  return stamp;
}

}  // namespace

std::filesystem::path LightProfile(const std::filesystem::path& game,
                                   const std::filesystem::path& cache) {
  try {
    const std::string stamp = Stamp(game);
    const fs::path ready = cache / "fc3-ready.txt";
    std::string found;
    if (std::ifstream stream(ready); stream) std::getline(stream, found);
    if (found != stamp) {
      fs::remove_all(cache);  // only ever our own clone
      Clone(game, cache);
      for (const char* name : kArchives) Patch(cache, name);
      std::ofstream(ready) << stamp << '\n';
    }
    std::fprintf(stderr, "profile: split-screen graphics in use\n");
    return cache;
  } catch (const std::exception& error) {
    std::fprintf(stderr, "profile: original graphics kept: %s\n", error.what());
    std::error_code ignored;
    fs::remove_all(cache, ignored);
    return game;
  }
}

}  // namespace fc3

// Called by the title's device setup (ci/lowres.py). Folder res1 lowers all three of its sizes,
// res2 leaves the back buffer at 1280x720.
extern "C" int fc3_dimension(int pair, int original) {
  static const int mode = [] {
    const int chosen = fc3::Switch("res1") ? 1 : fc3::Switch("res2") ? 2 : 0;
    std::fprintf(stderr, "profile: resolution mode %d\n", chosen);
    return chosen;
  }();
  if (mode == 0 || (mode == 2 && pair == 1)) return original;
  return original == 1280 ? 960 : 540;
}
