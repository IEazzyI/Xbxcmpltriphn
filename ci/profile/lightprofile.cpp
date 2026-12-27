#include "lightprofile.h"

#include <algorithm>
#include <cstdint>
#include <cstdlib>
#include <cstdio>
#include <functional>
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

// The attributes of one entry of a section, for example <Post> / <quality id="xenon" ...>.
void EditEntry(std::string& xml, const std::string& section, const std::string& id,
               const std::function<void(std::string&)>& change) {
  const size_t begin = xml.find("<" + section + ">"), end = xml.find("</" + section + ">");
  if (begin == std::string::npos || end == std::string::npos || end < begin) return;
  std::smatch entry;
  const std::string body = xml.substr(begin, end - begin);
  if (!std::regex_search(body, entry, std::regex("<quality\\s+id=\"" + id + "\"[^>]*>"))) return;
  std::string tag = entry.str();
  change(tag);
  std::fprintf(stderr, "profile: %s %s\n", section.c_str(), tag.c_str());
  xml.replace(begin + entry.position(), entry.length(), tag);
}

// The single player and split screen entries of the render quality list.
struct Entries {
  std::smatch full, light;
};

Entries FindEntries(const std::string& xml) {
  const std::regex single(R"rx(<quality\s+id="xenon"(?=\s+ResolutionX=)[^>]*?/>)rx");
  const std::regex split(R"rx(<quality\s+id="xenon_splitscreen"(?=\s+ResolutionX=)[^>]*?/>)rx");
  Entries found;
  Require(std::regex_search(xml, found.light, split), "no split-screen profile");
  Require(std::regex_search(xml, found.full, single), "no single-player profile");
  return found;
}

std::string Attribute(const std::string& tag, const std::string& name) {
  std::smatch match;
  return std::regex_search(tag, match, std::regex("\\s" + name + "=\"([^\"]*)\"")) ? match[1].str()
                                                                                  : std::string();
}

void SetAttribute(std::string& tag, const std::string& name, const std::string& value) {
  tag = std::regex_replace(tag, std::regex("(\\s" + name + "=\")[^\"]*\""), "$01" + value + "\"");
}

void Scale(std::string& tag, const std::string& name, double factor) {
  const std::string value = Attribute(tag, name);
  if (value.empty()) return;
  char text[32];
  std::snprintf(text, sizeof text, "%g", std::atof(value.c_str()) * factor);
  SetAttribute(tag, name, text);
}

std::string Edit(const std::string& xml, const std::map<std::string, std::string>& choices,
                 int shadow_divisor) {
  const Entries found = FindEntries(xml);
  std::string tag = found.full.str();
  for (const auto& [name, value] : choices) SetAttribute(tag, name, value);
  // The split screen entry turns this off together with its lighter geometry.
  const std::string light = found.light.str();
  const std::string geometry = Attribute(tag, "GeometryQuality");
  if (Attribute(tag, "EnableVertexBinding").empty() && !Attribute(light, "EnableVertexBinding").empty() &&
      geometry == Attribute(light, "GeometryQuality") &&
      geometry != Attribute(found.full.str(), "GeometryQuality")) {
    tag.insert(tag.rfind("/>"), "EnableVertexBinding=\"" + Attribute(light, "EnableVertexBinding") + "\" ");
  }
  std::fprintf(stderr, "profile: graphics %s\n", tag.c_str());
  std::string result = found.full.prefix().str() + tag + found.full.suffix().str();
  // "cfg.Name" is an attribute of the whole configuration, the <Profile> tag.
  if (const size_t begin = result.find("<Profile"); begin != std::string::npos) {
    const size_t length = result.find('>', begin) + 1 - begin;
    std::string root = result.substr(begin, length);
    for (const auto& [name, value] : choices) {
      if (name.rfind("cfg.", 0) == 0 && name != "cfg.SkipMips") {
        SetAttribute(root, name.substr(4), value);
      }
    }
    result.replace(begin, length, root);
  }

  // The launcher's clean-up switches change the chosen entries themselves.
  const auto chosen = [&choices](const char* key) {
    const auto it = choices.find(key);
    return it == choices.end() ? std::string() : it->second;
  };
  const bool no_ao = chosen("clean.ao") == "1", no_post = chosen("clean.post") == "1";
  const std::string decals = chosen("clean.decals"), small = chosen("clean.small");
  EditEntry(result, "Post", Attribute(tag, "PostFxQuality"), [&](std::string& entry) {
    if (no_ao) SetAttribute(entry, "SSAOLevel", "0");
    // Edge smoothing is its own switch: without it the map and thin things break into pixels.
    // The split screen entry has it off, so it is also switched on here.
    if (const std::string fxaa = chosen("fxaa"); !fxaa.empty()) SetAttribute(entry, "FXAALevel", fxaa);
    if (no_post) {
      for (const char* name : {"GameDepthOfField", "MotionBlur"}) {
        SetAttribute(entry, name, "0");
      }
    }
  });
  if (no_ao) {
    // The darkening under trees: full sky visibility means none.
    SetAttribute(result, "AmbientSkyOcclusionMinVisibility", "1");
    SetAttribute(result, "AmbientSkyOcclusionDynamicMinVisibility", "1");
  }
  EditEntry(result, "Geometry", Attribute(tag, "GeometryQuality"), [&](std::string& entry) {
    if (decals == "few" || decals == "none") {
      SetAttribute(entry, "MaxDecalCount", decals == "few" ? "40" : "1");
      SetAttribute(entry, "MaxDecalCountPerType", decals == "few" ? "10" : "1");
    }
    // Small things stop being drawn sooner as they get farther away.
    const double factor = std::max(1, std::atoi(small.c_str()));
    if (factor > 1) {
      for (const char* name : {"SceneObjectMinSize", "ClusterObjectMinSize"}) {
        Scale(entry, name, factor);
      }
    }
  });
  if (chosen("cfg.SkipMips") == "1") {
    // Start textures one level down: less memory, less sharp.
    EditEntry(result, "TextureResolution", Attribute(tag, "TextureResolutionQuality"),
              [](std::string& entry) { SetAttribute(entry, "SkipMips", "1"); });
  }
  if (chosen("shadow.range") == "2") {
    // Shadows end half as far away, so fewer things are drawn into the shadow maps.
    EditEntry(result, "Shadow", Attribute(tag, "ShadowQuality"), [](std::string& entry) {
      for (const char* name : {"SunShadowRange0", "SunShadowRange1", "SunShadowRange2"}) {
        const int value = std::atoi(Attribute(entry, name).c_str());
        if (value >= 2) SetAttribute(entry, name, std::to_string(value / 2));
      }
    });
  }
  if (shadow_divisor > 1) {
    EditEntry(result, "Shadow", Attribute(tag, "ShadowQuality"), [&](std::string& entry) {
      for (const char* name : {"ShadowMapSize", "CascadedShadowMapSize"}) {
        const int value = std::atoi(Attribute(entry, name).c_str());
        if (value >= 512) SetAttribute(entry, name, std::to_string(value / shadow_divisor));
      }
    });
  }
  return result;
}

// The entry is a zero byte, the LZMA properties and dictionary size, then a raw LZMA1 stream.
struct Packing {
  lzma_options_lzma options;
  lzma_filter filters[2];

  explicit Packing(const Bytes& payload) {
    Require(payload.size() >= 6 && payload[0] == 0, "unknown compression header");
    Require(!lzma_lzma_preset(&options, 6), "no lzma preset");
    options.lc = payload[1] % 9;
    options.lp = payload[1] / 9 % 5;
    options.pb = payload[1] / 45;
    options.dict_size = uint32_t(payload[2]) | uint32_t(payload[3]) << 8 |
                        uint32_t(payload[4]) << 16 | uint32_t(payload[5]) << 24;
    filters[0] = {LZMA_FILTER_LZMA1, &options};
    filters[1] = {LZMA_VLI_UNKNOWN, nullptr};
  }
};

std::string Unpack(const Bytes& payload, size_t unpacked_size) {
  Packing packing(payload);
  std::string xml(unpacked_size, '\0');
  lzma_stream decoder = LZMA_STREAM_INIT;
  Require(lzma_raw_decoder(&decoder, packing.filters) == LZMA_OK, "cannot start decoding");
  decoder.next_in = payload.data() + 6;
  decoder.avail_in = payload.size() - 6;
  decoder.next_out = reinterpret_cast<uint8_t*>(xml.data());
  decoder.avail_out = xml.size();
  const lzma_ret decoded = lzma_code(&decoder, LZMA_RUN);
  const size_t produced = decoder.total_out;
  lzma_end(&decoder);
  Require((decoded == LZMA_OK || decoded == LZMA_STREAM_END) && produced == unpacked_size,
          "cannot decode the render configuration");
  return xml;
}

Bytes Pack(const Bytes& like, const std::string& xml) {
  Packing packing(like);
  Bytes packed(like.begin(), like.begin() + 6);
  packed.resize(6 + xml.size() * 2 + 1024);
  size_t position = 6;
  Require(lzma_raw_buffer_encode(packing.filters, nullptr,
                                 reinterpret_cast<const uint8_t*>(xml.data()), xml.size(),
                                 packed.data(), &position, packed.size()) == LZMA_OK,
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

// Where one archive keeps its render configuration.
struct Entry {
  fs::path fat, dat;
  Bytes index, payload;
  size_t at = 0, unpacked = 0;
};

Entry Locate(const fs::path& dir, const std::string& name) {
  Entry e;
  e.fat = Find(dir, name + ".fat");
  e.dat = Find(dir, name + ".dat");
  e.index = Read(e.fat, 0, fs::file_size(e.fat));
  Require(e.index.size() >= 24, "short index");
  const size_t count = uint32_t(e.index[20]) | uint32_t(e.index[21]) << 8 |
                       uint32_t(e.index[22]) << 16 | uint32_t(e.index[23]) << 24;
  Require(24 + count * 20 <= e.index.size(), "truncated index");
  for (size_t i = 0; i < count; ++i) {
    e.at = 24 + i * 20;
    if ((uint64_t(Big(e.index, e.at)) << 32 | Big(e.index, e.at + 4)) != kRenderConfig) continue;
    const uint32_t size = Big(e.index, e.at + 8), high = Big(e.index, e.at + 12),
                   low = Big(e.index, e.at + 16);
    Require((size & 3) == 0, "unexpected entry layout");
    e.unpacked = size >> 2;
    e.payload = Read(e.dat, uint64_t(high) * 4 + (low >> 30), low & 0x3FFFFFFF);
    return e;
  }
  throw std::runtime_error("no render configuration in an archive");
}

void Patch(const fs::path& dir, const std::string& name,
           const std::map<std::string, std::string>& choices, int shadow_divisor) {
  Entry e = Locate(dir, name);
  const std::string xml = Edit(Unpack(e.payload, e.unpacked), choices, shadow_divisor);
  const Bytes packed = Pack(e.payload, xml);
  const uint64_t offset = fs::file_size(e.dat);
  std::ofstream out(e.dat, std::ios::binary | std::ios::app);
  out.write(reinterpret_cast<const char*>(packed.data()),
            static_cast<std::streamsize>(packed.size()));
  out.close();
  Require(out.good(), "cannot write an archive");
  PutBig(e.index, e.at + 8, uint32_t(xml.size()) << 2);
  PutBig(e.index, e.at + 12, uint32_t(offset >> 2));
  PutBig(e.index, e.at + 16, uint32_t(offset & 3) << 30 | uint32_t(packed.size()));
  std::ofstream table(e.fat, std::ios::binary | std::ios::trunc);
  table.write(reinterpret_cast<const char*>(e.index.data()),
              static_cast<std::streamsize>(e.index.size()));
  table.close();
  Require(table.good(), "cannot write an index");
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

// Changes when the game folder is replaced or the choices do.
std::string Stamp(const fs::path& game, const std::map<std::string, std::string>& choices,
                  int shadow_divisor) {
  std::string stamp = "5 " + game.string();
  for (const char* name : kArchives) {
    for (const char* extension : {".fat", ".dat"}) {
      stamp += " " + std::to_string(fs::file_size(Find(game, std::string(name) + extension)));
    }
  }
  for (const auto& [key, value] : choices) stamp += " " + key + "=" + value;
  return stamp + " /" + std::to_string(shadow_divisor);
}

// Values an attribute may take: the entries of the section named after it, plus whatever any
// quality entry already uses.
std::vector<std::string> Values(const std::string& xml, const std::string& name) {
  std::vector<std::string> values;
  const auto add = [&values](const std::string& value) {
    if (!value.empty() && std::find(values.begin(), values.end(), value) == values.end()) {
      values.push_back(value);
    }
  };
  // "ShadowQuality" lists its entries under <Shadow>, and so on; post effects under <Post>.
  const std::string section_name =
      name == "PostFxQuality" ? "Post" : name.substr(0, name.rfind("Quality"));
  const size_t begin = xml.find("<" + section_name + ">"), end = xml.find("</" + section_name + ">");
  if (begin != std::string::npos && end != std::string::npos && begin < end) {
    const std::string section = xml.substr(begin, end - begin);
    const std::regex id(R"rx(<quality\s+id="([^"]*)")rx");
    for (std::sregex_iterator it(section.begin(), section.end(), id), none; it != none; ++it) {
      add((*it)[1].str());
    }
  }
  const std::regex used("\\s" + name + "=\"([^\"]*)\"");
  for (std::sregex_iterator it(xml.begin(), xml.end(), used), none; it != none; ++it) {
    add((*it)[1].str());
  }
  return values;
}

}  // namespace

std::vector<Option> ReadOptions(const std::filesystem::path& game) {
  std::vector<Option> options;
  try {
    const Entry e = Locate(game, kArchives[0]);
    const std::string xml = Unpack(e.payload, e.unpacked);
    std::fprintf(stderr, "profile: render configuration follows\n%s\nprofile: end\n", xml.c_str());
    const Entries found = FindEntries(xml);
    const std::string full = found.full.str(), light = found.light.str();
    for (const char* name :
         {"ShadowQuality", "VegetationQuality", "TerrainQuality", "GeometryQuality",
          "TextureQuality", "TextureResolutionQuality", "WaterQuality", "PostFxQuality",
          "AmbientQuality", "DeferredAmbientQuality", "EnvironmentQuality", "Bloom", "Hdr",
          "ReflectionHdr"}) {
      Option option{name, {}, Attribute(full, name), Attribute(light, name)};
      if (option.original.empty()) continue;
      if (option.split.empty()) option.split = option.original;
      const std::string key = name;
      option.values = key == "Bloom" || key == "Hdr" || key == "ReflectionHdr"
                          ? std::vector<std::string>{"0", "1"}
                          : Values(xml, name);
      options.push_back(std::move(option));
    }
  } catch (const std::exception& error) {
    std::fprintf(stderr, "profile: cannot read the game's settings: %s\n", error.what());
  }
  return options;
}

std::filesystem::path ApplyProfile(const std::filesystem::path& game,
                                   const std::filesystem::path& cache,
                                   const std::map<std::string, std::string>& choices,
                                   int shadow_divisor) {
  try {
    const std::string stamp = Stamp(game, choices, shadow_divisor);
    const fs::path ready = cache / "fc3-ready.txt";
    std::string found;
    if (std::ifstream stream(ready); stream) std::getline(stream, found);
    if (found != stamp) {
      fs::remove_all(cache);  // only ever our own clone
      Clone(game, cache);
      for (const char* name : kArchives) Patch(cache, name, choices, shadow_divisor);
      std::ofstream(ready) << stamp << '\n';
    }
    std::fprintf(stderr, "profile: chosen graphics in use\n");
    return cache;
  } catch (const std::exception& error) {
    std::fprintf(stderr, "profile: original graphics kept: %s\n", error.what());
    std::error_code ignored;
    fs::remove_all(cache, ignored);
    return game;
  }
}

}  // namespace fc3
