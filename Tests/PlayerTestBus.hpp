#pragma once
#include "../Engine/PowerPC.hpp"

struct Context {
  uint64_t r[32]{}, lr=0, ctr=0, msr=0;
  uint32_t flags=0, vrsave=0, fps=0;
  uint8_t xer_ca=0, xer_ov=0, xer_so=0;
  double f[32]{};
  uint32_t v[128][4]{};
  uint32_t vscr_vec[4]{};
  uint8_t vscr_sat=0;
  uint32_t cr() const { return flags; }
  void set_cr(uint32_t value) { flags=value; }
  uint32_t xer() const { return uint32_t(xer_ca)<<29; }
  void set_xer(uint32_t value) { xer_ca=(value>>29)&1; }
  uint32_t fpscr_value() { return fps; }
  void set_fpscr_value(uint32_t value) { fps=value; }
};
struct Ram {
  Context& c;
  uint8_t data[8192]{};
  unsigned polls=0, calls=0;
  bool read(uint32_t p,unsigned n,uint64_t& v) {
    if (uint64_t(p)+n>sizeof(data)) return false;
    v=0;
    for (unsigned i=0;i<n;++i) v=(v<<8)|data[p+i];
    return true;
  }
  bool fetch(uint32_t p,uint32_t& op) {
    uint64_t v;
    if (!read(p,4,v)) return false;
    op=uint32_t(v);
    return true;
  }
  bool write(uint32_t p,unsigned n,uint64_t v) {
    if (uint64_t(p)+n>sizeof(data)) return false;
    for (unsigned i=0;i<n;++i) data[p+n-i-1]=uint8_t(v>>(8*i));
    return true;
  }
  bool exchange(uint32_t p,unsigned n,uint64_t old,uint64_t v,bool& ok) {
    uint64_t before;
    if (!read(p,n,before)) return false;
    ok=before==old;
    return !ok || write(p,n,v);
  }
  bool poll(uint32_t) { return ++polls<100; }
  bool system(uint32_t pc) { if (pc!=0x120) return false; ++calls; c.r[3]+=7; return true; }
  uint64_t ticks() { return 42; }
};
// Execute bytes through the normal fetch/decode/return path at a guest PC
// outside the small RAM used for the other tests.
struct InstructionBus : Ram {
  uint32_t start;
  bool fetch(uint32_t address, uint32_t& value) {
    return Ram::fetch(address-start,value);
  }
};
