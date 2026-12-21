#include "StaticCompiler.hpp"
#include <zlib.h>
#include <cstdio>
#include <fstream>
#include <string>
#include <span>
#include <cerrno>
#include <unistd.h>

namespace {
using namespace forge::aot;
using Buffer=std::vector<uint8_t>;
constexpr auto guestFile="Payload/XboxForgePlay.app/Frameworks/ForgeGuest.framework/ForgeGuest";
constexpr auto baseFile="Payload/XboxForgePlay.app/ForgeBase.dat";
static void expect(bool ok,const char* reason="Повреждён шаблон приложения.") {
  if (!ok) throw std::runtime_error(reason);
}
static Buffer load(const char* path) {
  std::ifstream stream(path,std::ios::binary|std::ios::ate);
  auto size=stream.tellg();
  expect(size>=22 && size<(128<<20));
  Buffer result(static_cast<size_t>(size));
  stream.seekg(0);
  expect(bool(stream.read(reinterpret_cast<char*>(result.data()),size)));
  return result;
}
template<class T> T get(Bytes data,size_t offset) {
  expect(offset<=data.size() && sizeof(T)<=data.size()-offset);
  T value;
  std::memcpy(&value,data.data()+offset,sizeof(value));
  return value;
}
template<class T> void put(Buffer& v,T n) {
  auto p=reinterpret_cast<const uint8_t*>(&n);
  v.insert(v.end(),p,p+sizeof(T));
}
using H=uint16_t;

// Append two entries to the build-time ZIP. The unsigned template contains
// only a clean app and an unmodified Xbox runtime. No installed signature,
// user files, injected libraries, profile or original XEX are copied.
struct Package {
  std::ofstream file;
  Buffer index;
  H count;
  void write(Bytes b) {
    file.write(reinterpret_cast<const char*>(b.data()),std::streamsize(b.size()));
    expect(bool(file),"Ошибка записи IPA. Проверь свободное место.");
  }
  W position() {
    auto pos=file.tellp();
    expect(pos>=0 && pos<0x80000000ll);
    return W(pos);
  }
  Package(const char* path,Bytes base):file(path,std::ios::binary|std::ios::trunc) {
    expect(bool(file),"Не удалось создать временный IPA.");
    size_t e=base.size()-22;
    expect(get<W>(base,e)==0x06054b50 && !get<H>(base,e+20));
    count=get<H>(base,e+10);
    W start=get<W>(base,e+16);
    expect(count<65533 && U(start)+get<W>(base,e+12)==e && get<W>(base,start)==0x02014b50);
    write(base.first(start));
    index.assign(base.begin()+start,base.begin()+e);
  }
  void add(const std::string& name,Bytes data,W mode,W crc,W length,bool compressed) {
    W offset=position();
    Buffer common;
    put<H>(common,20); put<H>(common,0); put<H>(common,compressed?8:0);
    put<W>(common,0x58210000); put(common,crc); put<W>(common,W(data.size())); put(common,length);
    put<H>(common,H(name.size())); put<H>(common,0);
    Buffer header;
    put<W>(header,0x04034b50);
    header.insert(header.end(),common.begin(),common.end());
    header.insert(header.end(),name.begin(),name.end());
    write(header);
    write(data);
    put<W>(index,0x02014b50); put<H>(index,0x0314);
    index.insert(index.end(),common.begin(),common.end());
    put<W>(index,0); put<H>(index,0); put<W>(index,mode<<16); put<W>(index,offset);
    index.insert(index.end(),name.begin(),name.end());
    ++count;
  }
  void finish() {
    W at=position();
    write(index);
    Buffer end;
    put<W>(end,0x06054b50); put<W>(end,0);
    put(end,count); put(end,count); put<W>(end,W(index.size())); put(end,at); put<H>(end,0);
    write(end);
    file.close();
    expect(bool(file),"Не удалось сохранить IPA.");
  }
};
struct Deflate {
  z_stream z{};
  W length=0,crc=0;
  Buffer packed;
  Deflate() { expect(deflateInit2(&z,1,Z_DEFLATED,-15,8,Z_DEFAULT_STRATEGY)==Z_OK); }
  ~Deflate() { deflateEnd(&z); }
  void append(Bytes data,bool final=false) {
    z.next_in=const_cast<uint8_t*>(data.data());
    z.avail_in=uInt(data.size());
    length+=z.avail_in;
    if (z.avail_in) crc=W(crc32(crc,z.next_in,z.avail_in));
    do {
      size_t pos=packed.size();
      packed.resize(pos+65536);
      z.next_out=packed.data()+pos;
      z.avail_out=65536;
      int status=deflate(&z,final?Z_FINISH:Z_NO_FLUSH);
      expect(status==Z_OK || status==Z_STREAM_END,"Ошибка сжатия ARM64.");
      packed.resize(pos+65536-z.avail_out);
      if (status==Z_STREAM_END) break;
    } while (z.avail_in || final);
  }
};
void pack(const char* basePath,const char* slotPath,const char* path,const std::vector<W>& code) {
  auto base=load(basePath),slot=load(slotPath);
  W head=get<W>(slot,8),tail=get<W>(slot,12);
  expect(std::memcmp(slot.data(),"XFTEMPL1",8)==0 && 16ull+head+tail==slot.size() &&
         head>=32 && !(head&15) && get<W>(slot,16)==0xfeedfacf &&
         get<W>(slot,20)==0x0100000c && get<W>(slot,28)==6 && code.size()<=capacity/4);
  Package zip(path,base);
  zip.add(baseFile,base,0100644,W(crc32(0,base.data(),uInt(base.size()))),W(base.size()),false);
  Deflate d;
  d.append(Bytes(slot).subspan(16,head));
  d.append({reinterpret_cast<const uint8_t*>(code.data()),code.size()*4});
  static constexpr uint8_t zeros[65536]={};
  for (size_t left=capacity-code.size()*4;left;) {
    size_t n=std::min(left,sizeof(zeros));
    d.append({zeros,n});
    left-=n;
  }
  d.append(Bytes(slot).last(tail),true);
  zip.add(guestFile,d.packed,0100755,d.crc,d.length,true);
  zip.finish();
}
} // namespace

extern "C" const char* forge_build_game(const void* file,size_t length,const void* loaded,size_t size,
                                       const void* profile,size_t bytes,const char* base,
                                       const char* slot,const char* path) {
  static thread_local std::string result;
  std::string temp=std::string(path)+".partial";
  try {
    expect(file && loaded && size && length,"Нет образа Xbox 360.");
    auto module=Module::parse({static_cast<const uint8_t*>(file),length},size);
    expect(bytes<=65536 && bytes%4==0 && (profile || !bytes));
    std::vector<W> hints(bytes/4);
    if (bytes) std::memcpy(hints.data(),profile,bytes);
    auto code=compile(module,{static_cast<const uint8_t*>(loaded),size},hints);
    View view;
    expect(view.open(code.data(),code.size()*4),"Проверка модуля ARM64 не прошла.");
    pack(base,slot,temp.c_str(),code);
    // Destination is inside a private, fresh export directory.
    expect(rename(temp.c_str(),path)==0,"Не удалось завершить сохранение IPA.");
    auto& h=view.h;
    char report[640];
    std::snprintf(report,sizeof(report),
      "Xbox 360 • %08X / %08X\nТочка входа %08X\nARM64 • %u блоков, %u команд PowerPC\n"
      "Обработчики ядра • %u\nИнтерпретатор • %u\nГраниц функций из профиля • %u",
      h.title,h.media,h.entry,h.blocks,h.native,h.helpers,h.slow,h.hints);
    result=report;
  } catch (const std::exception& e) {
    unlink(temp.c_str());
    result=e.what();
  }
  return result.c_str();
}
