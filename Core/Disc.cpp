#include "Image.hpp"
#include <algorithm>
#include <cctype>
#include <fstream>
#include <unordered_set>
namespace power {
static std::string lower(std::string s){
  for(auto& c:s) if(c>='A'&&c<='Z') c+=32;
  return s;
}
class File {
  std::ifstream stream;
public:
  uint64_t size;
  File(const Path& path):stream(path,std::ios::binary|std::ios::ate){
    check(bool(stream)&&stream.tellg()>0,"Файл недоступен или пуст.");
    size=uint64_t(stream.tellg());
  }
  Bytes slice(uint64_t pos,uint64_t count){
    check(pos<=size && count<=size-pos && count<=128ull*1024*1024,
          "Размер или смещение выходит за границы файла либо лимит в 128 МиБ.");
    Bytes data(count);
    stream.seekg(pos);
    check(bool(stream.read((char*)data.data(),count)),"Чтение прервано. Проверь файл в «Файлах».");
    return data;
  }
};
static Word le(Span src,size_t i){
  return Word(src[i])|Word(src[i+1])<<8|Word(src[i+2])<<16|Word(src[i+3])<<24;
}
Bytes executable(const Path& input) {
  File file(input);
  if(lower(input.extension().string())!=".iso") return file.slice(0,file.size);
  constexpr uint64_t sector=2048;
  for(uint64_t base:{0,0x2080000,0xfd90000,0xfb20,0x20600,0x18300000}){
    if(base+33*sector>file.size) continue;
    auto volume=file.slice(base+32*sector,sector);
    if(std::string_view((char*)volume.data(),20)!="MICROSOFT*XBOX*MEDIA") continue;
    Word size=le(volume,24);
    if(size<14||size>32*1024*1024) continue;
    auto dir=file.slice(base+sector*le(volume,20),size);
    std::vector<size_t> stack{0};
    std::unordered_set<size_t> seen;
    uint64_t offset=0,n=0;
    while(!stack.empty()){
      size_t i=stack.back();stack.pop_back();
      check(i+2<=size&&seen.insert(i).second&&seen.size()<262144,"Некорректный каталог XDVDFS.");
      if(dir[i]==255&&dir[i+1]==255){
        auto next=(i/sector+1)*sector;
        if(i%sector && next<size)stack.push_back(next);
        continue;
      }
      check(i+14<=size && i+14+dir[i+13]<=size && dir[i+13]>0,"Некорректное имя XDVDFS.");
      if(!(dir[i+12]&16)&&lower(std::string((char*)dir.data()+i+14,dir[i+13]))=="default.xex"){
        check(!offset,"В корне диска несколько default.xex.");
        offset=base+sector*le(dir,i+4);n=le(dir,i+8);
        check(offset&&n>=24,"Пустой default.xex.");
      }
      for(size_t p:{i,i+2})if(Word j=dir[p]+256*dir[p+1])stack.push_back(j*4);
    }
    if(offset) return file.slice(offset,n);
  }
  throw std::runtime_error("В ISO не найден раздел XDVDFS с default.xex.");
}
Image read(const Path& file) {
  auto data=executable(file);
  if(lower(file.extension().string())==".ppc"){
    check(data.size()>=4 && data.size()%4==0 && data.size()<=8u<<20,
          "Нужен блок PowerPC с порядком байтов big-endian, до 8 МиБ.");
    Image i;
    i.base=i.entry=0x82000000;
    i.code.push_back({i.entry,i.entry+Word(data.size())}); i.memory=std::move(data);
    return i;
  }
  return parse(data);
}
} // namespace power
