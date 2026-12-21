#pragma once
#include <cstdint>
#include <filesystem>
#include <string>
#include <vector>
#include <span>
#include <stdexcept>
namespace power {
using Word=uint32_t;
using Bytes=std::vector<uint8_t>;
using Path=std::filesystem::path;
using Span=std::span<const uint8_t>;
template<class T> inline void check(bool value,const T& reason) {
  if(!value) throw std::runtime_error(reason);
}
inline Word be(Span bytes,size_t i) {
  check(i<=bytes.size() && bytes.size()-i>=4,"Неполное 32-битное слово.");
  return (Word(bytes[i])<<24)|(Word(bytes[i+1])<<16)|(Word(bytes[i+2])<<8)|bytes[i+3];
}
struct Section { Word first,limit; };
struct Library { std::string name; std::vector<Word> slots; };
struct Image {
  Word base=0,entry=0,title=0,media=0;
  Bytes memory;
  std::vector<Section> code;
  std::vector<Library> imports;
  bool contains(Word pc) const {
    for (auto r:code) if(pc>=r.first && pc<r.limit && !(pc&3)) return true;
    return false;
  }
};
Bytes executable(const Path&);
Image parse(Span);
Image read(const Path&);
} // namespace power
