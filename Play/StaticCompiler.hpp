#pragma once
#include "ARMBlocks.hpp"

namespace forge::aot {
using Bytes=std::span<const uint8_t>;
inline W be(Bytes data,size_t at) {
  if (at>data.size() || data.size()-at<4) throw std::runtime_error("Оборванный заголовок XEX2.");
  W v;
  std::memcpy(&v,data.data()+at,4);
  return __builtin_bswap32(v);
}

struct Range { W begin,end; };
struct Module {
  Header h{};
  std::vector<Range> code;

  static Module parse(Bytes xex,size_t available) {
    if (be(xex,0)!=0x58455832) throw std::runtime_error("Нужен модуль XEX2.");
    W size=be(xex,8),sec=be(xex,16),n=be(xex,20);
    if (size>xex.size() || size<24 || n>(size-24)/8 ||
        sec<24+n*8 || sec>size || size-sec<0x184)
      throw std::runtime_error("Неверные границы заголовка XEX2.");
    xex=xex.first(size);
    Module m;
    auto& h=m.h;
    h.signature=magic; h.version=abi; h.base=be(xex,sec+0x110);
    for (W i=0;i<n;i++) {
      W key=be(xex,24+8*i), val=be(xex,28+8*i);
      if (key==0x10100) h.entry=val;
      if (key==0x10201) h.base=val;
      if (key==0x40006 && val<=size-24) {
        h.media=be(xex,val);
        h.revision=be(xex,val+4);
        h.title=be(xex,val+12);
      }
    }
    W length=be(xex,sec+4),count=be(xex,sec+0x180);
    if (!h.title || !h.base || (h.base&4095) || (h.entry&3) || !length ||
        length>available || length>(64u<<20) || U(h.base)+length>UINT32_MAX ||
        !count || count>(size-sec-0x184)/24)
      throw std::runtime_error("Неверная карта разделов Xbox 360.");
    U pages=0;
    for (W i=0;i<count;i++) pages+=be(xex,sec+0x184+24*i)>>4;
    W pageSize=pages*65536>=length && pages*65536<length+65536 ? 65536 : 4096;
    if (pages*pageSize<length || pages*pageSize>=length+pageSize)
      throw std::runtime_error("Размер страниц XEX2 не совпадает с образом.");
    U offset=0;
    bool entry=false;
    for (W i=0;i<count;i++) {
      W descriptor=be(xex,sec+0x184+i*24);
      U end=offset+U(descriptor>>4)*pageSize;
      if ((descriptor&15)==1 && end>offset) {
        W low=h.base+W(offset), high=h.base+(W(std::min<U>(end,length))&~3u);
        if (high<=low) throw std::runtime_error("Пустая секция команд.");
        if (!m.code.empty() && m.code.back().end==low) m.code.back().end=high;
        else m.code.push_back({low,high});
        if (h.entry>=low && h.entry<high) entry=true;
      }
      offset=end;
    }
    if (!entry) throw std::runtime_error("Точка входа лежит вне кода XEX2.");
    h.first=m.code.front().begin;
    h.count=(m.code.back().end-h.first)/4;
    h.text=16+2*h.count;
    return m;
  }
};

inline Kind helper(W w) {
  switch (W op=w>>26; op) {
    case 4: case 5: case 6: return Vector;
    case 59: case 63: return Float;
    case 31: return Extended;
    case 58: case 62: return Double;
    default: return op>=32 && op<56 && op!=46 && op!=47 ? Memory : Slow;
  }
}

// Analyze the original code sections, including callbacks only reached
// through data. The two branch successors and block split follow XenonAnalyse
// Function::Analyze (MIT, hedge-dev). Store all PCs, even interior indirect
// targets. An entry can start halfway through a leaf without replaying it.
inline std::vector<W> compile(Module module,Bytes image,std::span<const W> hints={}) {
  auto& h=module.h;
  if (h.text>=capacity/4) throw std::runtime_error("Индекс не помещается в модуль ARM64.");
  std::vector<W> out;
  out.reserve(std::min<size_t>(capacity/4,h.text+size_t(h.count)*4));
  out.resize(h.text);
  auto item=[&](W pc){ return 16+(pc-h.first)/2; };
  std::vector<bool> starts(h.count);
  auto mark=[&](W addr) {
    if ((addr&3) || addr<h.first || (addr-h.first)/4>=h.count) return false;
    starts[(addr-h.first)/4]=true;
    return true;
  };
  mark(h.entry);
  for (W a:hints) if (mark(a)) ++h.hints;
  for (auto range:module.code) {
    mark(range.begin);
    for (W pc=range.begin;pc<range.end;pc+=4) {
      W word=be(image,pc-h.base);
      out[item(pc)]=word;
      if (branchOp(word)) {
        mark(pc+4);
        if (word>>26!=19) mark(destination(pc,word));
      }
    }
  }
  Emitter arm{out};
  // All offsets are in 32-bit words. Only the compiler assigns them.
  for (auto range:module.code) {
    for (W pc=range.begin;pc<range.end;) {
      if (out.size()+256>capacity/4) throw std::runtime_error("Нет места в шаблоне ARM64. Неполная сборка отменена.");
      W first=pc;
      unsigned n=0;
      while (pc<range.end && n<maxBlock) {
        if (n && (starts[(pc-h.first)/4] || !(pc&4095))) break;
        W at=item(pc),word=out[at],start=W(out.size());
        if (!arm.append(pc,word)) break;
        out[at+1]=start<<4;
        ++n;
        pc+=4;
        if (branchOp(word)) break;
      }
      if (n) {
        arm.finish();
        for (unsigned k=0;k<n;++k) out[item(first+k*4)+1]|=(n-k);
        h.native+=n;
        ++h.blocks;
      } else {
        W at=item(pc);
        auto kind=helper(out[at]);
        out[at+1]=kind;
        if (kind==Slow) ++h.slow; else ++h.helpers;
        pc+=4;
      }
    }
  }
  if (!h.native) throw std::runtime_error("Не найдено команд для ARM64.");
  h.end=W(out.size());
  std::memcpy(out.data(),&h,sizeof(h));
  return out;
}
} // namespace forge::aot
