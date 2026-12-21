#pragma once
#include "Image.hpp"
#include <fstream>
#include <zlib.h>
namespace power {
// Files are compressed and released one at a time. No second copy of the disc.
class Archive {
  struct Item { std::string name; Word crc,size,packed,start; };
  std::ofstream out;
  std::vector<Item> entries;
  Word position(){
    auto p=out.tellp();
    check(p>=0 && uint64_t(p)<UINT32_MAX,"Проект превышает 4 ГиБ.");
    return Word(p);
  }
  void put2(Word w){out.put(char(w)); out.put(char(w>>8));}
  void put4(Word w){put2(w);put2(w>>16);}
  void fields(const Item& i){
    put2(20);put2(0x800);put2(8);put2(0);put2(0x21);
    put4(i.crc);put4(i.packed);put4(i.size);put2(i.name.size());put2(0);
  }
public:
  explicit Archive(const Path& path):out(path,std::ios::binary){
    check(out.good(),"Не удалось создать архив.");
    out.exceptions(std::ios::badbit|std::ios::failbit);
  }
  void add(std::string name,std::string_view data){
    check(data.size()<(128ull<<20) && entries.size()<65534 && name.size()<65535,"Слишком большой файл в проекте.");
    z_stream z{};
    check(deflateInit2(&z,2,Z_DEFLATED,-15,8,Z_DEFAULT_STRATEGY)==Z_OK,"Ошибка инициализации ZIP.");
    struct End { z_stream& stream; ~End(){deflateEnd(&stream);} } end{z};
    Bytes buf(deflateBound(&z,data.size()));
    z.next_in=(Bytef*)data.data();z.avail_in=uInt(data.size());
    z.next_out=buf.data();z.avail_out=uInt(buf.size());
    auto crc=crc32(0,z.next_in,z.avail_in);
    check(deflate(&z,Z_FINISH)==Z_STREAM_END,"Ошибка упаковки ZIP.");
    entries.push_back({name,Word(crc),Word(data.size()),Word(z.total_out),position()});
    put4(0x04034b50);fields(entries.back());
    out<<name;out.write((char*)buf.data(),z.total_out);
  }
  void finish(){
    auto offset=position();
    for(const auto& item:entries){
      put4(0x02014b50);put2(20);fields(item);
      put2(0);put2(0);put2(0);put4(0);put4(item.start);out<<item.name;
    }
    auto bytes=position()-offset;
    put4(0x06054b50);put4(0);put2(entries.size());put2(entries.size());
    put4(bytes);put4(offset);put2(0);out.close();
  }
};
} // namespace power
