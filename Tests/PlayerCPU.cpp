#include "../Engine/PowerPC.hpp"
#include <cassert>
#include <cstdio>
#include <initializer_list>

struct Context {
  uint64_t r[32]{}, lr=0, ctr=0, msr=0;
  uint32_t flags=0, vrsave=0, fps=0;
  uint8_t xer_ca=0, xer_ov=0, xer_so=0;
  double f[32]{};
  uint32_t v[128][4]{};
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
int main() {
  Context c;
  Ram bus{c};
  forge::PowerPC<Context,Ram> cpu{c,bus};
  auto run=[&](std::initializer_list<uint32_t> words) {
    uint32_t p=0x100;
    for(auto op:words) { assert(bus.write(p,4,op)); p+=4; }
    c.lr=0xbcbcbcbc;
    bus.polls=0;
    return cpu.run(0x100,c.lr);
  };
  // sum from 5 down to 1, compare and return
  assert(run({0x38600000,0x38800005,0x7c632214,0x3484ffff,0x4082fff8,0x4e800020}));
  assert(c.r[3]==15 && c.r[4]==0 && (c.cr()>>28)==2);
  // mflr, bl, imported sc 2, blr, mtlr, blr
  assert(run({0x7c0802a6,0x4800001d,0x7c0803a6,0x4e800020,0,0,0,0,0x44000042,0x4e800020}));
  assert(c.r[3]==22 && bus.calls==1);
  c.r[1]=0x800;
  assert(run({0x3c601234,0x60635678,0x9461fffc,0x80810000,0xf8810008,0xe8a10008,0x4e800020}));
  assert(c.r[1]==0x7fc && c.r[5]==0x12345678 && bus.data[0x7fc]==0x12);
  assert(run({0x7cc00828,0x38c60001,0x7cc0092d,0x4e800020}));
  assert(bus.data[0x7ff]==0x79 && (c.cr()>>28)==2);
  c.f[1]=2.5; c.f[2]=1.5;
  assert(run({0xfc61102a,0x4e800020}) && c.f[3]==4.);
  c.v[1][0]=0x1234; c.v[2][0]=0x1122;
  assert(run({0x106114c4,0x4e800020}) && c.v[3][0]==0x0316);
  c.v[33][1]=std::bit_cast<uint32_t>(1.5f);
  c.v[34][1]=std::bit_cast<uint32_t>(-0.5f);
  assert(run({0x14611035,0x4e800020}) && c.v[35][1]==std::bit_cast<uint32_t>(1.f));
  assert(!run({0}) && cpu.pc==0x100 && cpu.word==0 && cpu.error);
  assert(!run({0x44000042}) && bus.calls==1);
  assert(!run({0x8060ffff}));
  assert(!run({0x48000000}) && bus.polls==100);
  // PPC64 big-endian .text produced with LLVM 17 (-O3, cpu=ppc64).
  // Move sprites around a 1024-unit track. Test the emitted machine code
  // against the reference calculation over both directions and wraparound.
  for (unsigned ticks=1;ticks<=64;++ticks) {
    c.r[3]=0x1000; c.r[4]=0x1800; c.r[5]=ticks; c.r[6]=256;
    uint64_t score=0;
    for (unsigned i=0;i<256;++i) {
      bus.write(0x1000+4*i,4,i*13);
      bus.write(0x1800+4*i,4,i-128);
      auto pos=(i*13+(i-128)*ticks)&1023;
      score+=pos*pos;
    }
    assert(run({0x38e00001,0x28260001,0x4181000c,0x60e60000,0x48000004,
                0x3884fffc,0x7cc903a6,0x38c3fffc,0x38600000,0x84e40004,
                0x85060004,0x7ce729d2,0x7ce74214,0x78e705a0,0x90e60000,
                0x7d0739d2,0x7c634214,0x4200ffe0,0x4e800020}));
    assert(c.r[3]==score);
    for (unsigned i=0;i<256;++i) {
      uint64_t v;
      assert(bus.read(0x1000+4*i,4,v) && v==((i*13+(i-128)*ticks)&1023));
    }
  }
  puts("PASS compiled PPC64 loop for 16384 positions");
  puts("PASS PowerPC loop, ABI, imports, memory, atomic, FPU, VMX, VMX128 and fault handling");
}
