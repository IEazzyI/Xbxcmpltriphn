#pragma once
#include <bit>
#include <cstdint>
#include <cstddef>
#include <cstring>

namespace forge::aot {
using W = uint32_t;
using U = uint64_t;
constexpr W magic = 0x58464131, abi = 1;
constexpr size_t capacity = 256ull << 20;
constexpr unsigned maxBlock = 12;
enum Kind : W { Empty, Slow, Memory, Vector, Float, Extended, Double, Native = 256 };
struct Header {
  W signature, version, title, media, base, entry, first, count;
  W text, end, blocks, native, helpers, slow, hints, revision;
};
struct Record { W word, route; };
static_assert(sizeof(Header)==64 && sizeof(Record)==8);

// Only a framework installed with this application can supply code. PC
// lookups are offsets in a signed, immutable section, never guest pointers.
struct View {
  const W* words=nullptr;
  Header h{};
  bool open(const void* data,size_t size) {
    words=nullptr;
    if (!data || size<sizeof(h) || (uintptr_t(data)&3)) return false;
    std::memcpy(&h,data,sizeof(h));
    if (h.signature!=magic || h.version!=abi || !h.count || !h.title ||
        (h.first&3) || (h.entry&3) || h.first<h.base ||
        h.first+4ull*h.count>0x100000000ull || h.entry<h.first ||
        h.entry>=h.first+4ull*h.count || h.text!=16+2ull*h.count ||
        h.text>=h.end || 4ull*h.end>size || 4ull*h.end>capacity ||
        !h.blocks || h.native<h.blocks || U(h.native)+h.helpers+h.slow>h.count) return false;
    words=static_cast<const W*>(data);
    return true;
  }
  bool matches(W title,W media,W base,W entry) const {
    return words && h.title==title && h.media==media && h.base==base && h.entry==entry;
  }
  Record at(W i) const { return {words[16+2*i],words[17+2*i]}; }

  // The loader rewrites import thunks, and a TU can alter individual blocks.
  // Compare the actual words before running a block, as in fc3_hot_guest.
  template<class CPU> W run(CPU& cpu,W stop,W& next,unsigned& retired) const {
    if (!words || cpu.pc<h.first || (cpu.pc&3)) return Slow;
    W i=(cpu.pc-h.first)/4;
    if (i>=h.count) return Slow;
    auto rec=at(i);
    if (!rec.route || rec.word!=cpu.word) return Slow;
    if (rec.route<Native) return rec.route;
    W count=rec.route&15, code=rec.route>>4;
    if (!count || count>maxBlock || count>h.count-i || code<h.text || code>=h.end ||
        (stop-cpu.pc)<count*4) return Slow;
    for (W k=1;k<count;k++) {
      W actual=0;
      if (!cpu.bus.fetch(cpu.pc+k*4,actual) || actual!=at(i+k).word) return Slow;
    }
    using Fn=U(*)(U*,U*,U*,W,W,W);
    auto& c=cpu.c;
    W cr=W(c.cr());
    auto fn=std::bit_cast<Fn>(words+code);
    U result=fn(c.r,&c.lr,&c.ctr,cr,W(c.xer_so),cpu.pc+count*4);
    if (W(result>>32)!=cr) c.set_cr(W(result>>32));
    next=W(result);
    retired=count;
    // Register snapshots belong to the last instruction of the run.
    cpu.pc+=(count-1)*4;
    cpu.word=at(i+count-1).word;
    return Native;
  }
};
} // namespace forge::aot
