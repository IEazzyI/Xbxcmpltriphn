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

#include "PlayerMemory.hpp"
#include "PlayerFaults.hpp"
#include "PlayerConcurrency.hpp"

static void testPackedVectors() {
  Context c;
  InstructionBus bus{{c},0x83D93CFC};
  c.lr=0xbcbcbcbc;
  forge::PowerPC<Context,InstructionBus> cpu{c,bus};
  using Vec = decltype(cpu)::Vec;
  auto run=[&](uint32_t word) {
    assert(bus.write(0,4,word) && bus.write(4,4,0x4e800020u));
    bus.polls=0;
    return cpu.run(bus.start,c.lr);
  };
  auto unary=[](unsigned op,unsigned dest,unsigned src,unsigned imm=0,unsigned shift=0) {
    return op | ((dest&31)<<21) | ((dest>>5)<<2) | ((src&31)<<11) |
           (src>>5) | (imm<<16) | (shift<<6);
  };
  auto binary=[&](unsigned op,unsigned dest,unsigned a,unsigned b) {
    return unary(op,dest,b,a&31) | (a&32) | ((a&64)<<4);
  };
  // vupkd3d128 v63,v63,4 must read its own last lane before writing x,y,z,w.
  cpu.storeVec(63,{0xcdcdcdcd,0xcdcdcdcd,0x7fffffff,0x007ffff8});
  assert(run(0x1be4fff5));
  assert(cpu.pc==c.lr && cpu.word==0x4e800020 && !cpu.error);
  assert((cpu.loadVec(63)==Vec{0x4040007f,0x403ffff8,0,0x3f800000}));
  puts("PASS 83D93CFC / 1BE4FFF5: vupkd3d128 v63,v63,4 then blr");

  constexpr uint32_t unpack=0x180007f0,pack=0x18000610;
  for (unsigned x=0;x<65536;++x) {
    unsigned d=x&127, b=(x>>7)&127;
    cpu.storeVec(b,{0,0,0,(x<<16)|x});
    assert(run(unary(unpack,d,b,4+(x>>14))));
    uint32_t expected=x==32768?0x7fc00000u:uint32_t(0x40400000+int(int16_t(x)));
    assert((cpu.loadVec(d)==Vec{expected,expected,0,0x3f800000}));
    assert(run(unary(pack,d,d,5)));
    assert(c.v[d][3]==(x<<16|x));
    assert(run(unary(unpack,d,d,12)));
    assert(run(unary(pack,d,d,13)));
    uint32_t half=(x&0x7c00)?x:x&0x8000;
    assert(c.v[d][3]==(half<<16|half));
  }
  assert(!c.vscr_sat);
  cpu.storeVec(88,{1,2,3,0x04010203});
  assert(run(unary(unpack,120,88)));
  assert((cpu.loadVec(120)==Vec{0x3f800001,0x3f800002,0x3f800003,0x3f800004}));
  cpu.storeVec(88,{0x40400001,0x40400002,0x40400003,0x40400004});
  assert(run(unary(pack,88,88,1,3)) && c.v[88][0]==0x04010203);
  cpu.storeVec(88,{0,0,0x80007fff,0xffff0001});
  assert(run(unary(unpack,88,88,16)));
  assert((cpu.loadVec(88)==Vec{0x7fc00000,0x40407fff,0x403fffff,0x40400001}));
  assert(run(unary(pack,88,88,18,2)));
  assert(c.v[88][0]==0x80007fff && c.v[88][1]==0xffff0001);
  cpu.storeVec(88,{0,0,0x7c00fc00,0x8001ffff});
  assert(run(unary(unpack,88,88,20)));
  assert((cpu.loadVec(88)==Vec{0x47800000,0xc7800000,0x80000000,0xc7ffe000}));
  assert(run(unary(pack,88,88,22)) && c.v[88][2]==0x7c00fc00 && c.v[88][3]==0x8000ffff);
  for (unsigned width : {10,20}) {
    unsigned type=width==10?2:6;
    uint64_t raw=1 | (uint64_t((1u<<width)-2)<<width) | (uint64_t(3)<<(width*2)) | (uint64_t(2)<<(width*3));
    cpu.storeVec(88,{0,0,uint32_t(raw>>32),uint32_t(raw)});
    assert(run(unary(unpack,88,88,type*4)));
    assert((cpu.loadVec(88)==Vec{0x40400001,0x403ffffe,0x40400003,0x3f800002}));
    c.v[88][3]=0x40400002;
    assert(run(unary(pack,88,88,type*4+2)));
    assert(c.v[88][2]==uint32_t(raw>>32) && c.v[88][3]==uint32_t(raw));
  }
  cpu.storeVec(127,{1,2,3,4});
  assert(run(unary(0x18000710,127,127,10,1)));
  assert((cpu.loadVec(127)==Vec{2,2,4,4}));
  auto saved=cpu.loadVec(127);
  assert(!run(unary(unpack,127,127,28)) && cpu.pc==bus.start && cpu.loadVec(127)==saved);
  assert(!run(unary(pack,127,127,0)) && cpu.loadVec(127)==saved);

  cpu.storeVec(99,{0x7fff8000,0x00020003,0x00040005,0x00060007});
  cpu.storeVec(66,{0x00080009,0x000a000b,0x000c000d,0x000e000f});
  assert(run(binary(0x14000200,125,99,66)));
  assert((cpu.loadVec(125)==Vec{0x7f800203,0x04050607,0x08090a0b,0x0c0d0e0f}));
  assert(c.vscr_sat==1 && run(0x10200604) && c.v[1][3]==1);
  assert(run(0x10000644) && !c.vscr_sat);
  assert(run(unary(0x18000380,125,125)) && c.v[125][0]==0x007fff80);
  assert(run(unary(0x180007a0,125,125)) && c.v[125][1]==0xffffff80);
  cpu.storeVec(99,{0x01020304,0x05060708,0x090a0b0c,0x0d0e0f10});
  c.v[66][3]=8;
  assert(run(binary(0x14000390,125,99,66)));
  assert(c.v[125][0]==0x02030405 && c.v[125][3]==0x0e0f1000);
  assert(run(binary(0x140003d0,125,99,66)));
  assert(c.v[125][0]==0x00010203 && c.v[125][3]==0x0c0d0e0f);
  cpu.storeVec(99,{0,0x40000000,0xc0000000,0x7fc00000});
  cpu.storeVec(66,{0x3f800000,0x3f800000,0x3f800000,0x3f800000});
  assert(run(binary(0x180001c0,125,99,66)));
  assert((cpu.loadVec(125)==Vec{0,0x80000000,0x40000000,0xc0000000}));
  assert((c.cr()&0xf0)==0);
  assert(run(binary(0x180001c0,125,66,66)) && (c.cr()&0xf0)==0x20);
  puts("PASS 65536 SHORT and Xenon half encodings, 128 vector registers, all D3D formats, saturation and bounds");
}

static void testIntegerVectors() {
  Context c;
  InstructionBus bus{{c},0x8241fac4};
  c.lr=0xbcbcbcbc;
  forge::PowerPC<Context,InstructionBus> cpu{c,bus};
  using Vec=decltype(cpu)::Vec;
  auto run=[&](uint32_t word) {
    assert(bus.write(0,4,word) && bus.write(4,4,0x4e800020));
    bus.polls=0;
    return cpu.run(bus.start,c.lr);
  };
  const Vec left{0x8001ff02,0x03040506,0x0708090a,0x0b0c0d0e};
  const Vec right{0xf0011102,0x13141516,0x1718191a,0x1b1c1d1e};
  cpu.storeVec(0,left);
  cpu.storeVec(13,right);
  c.flags=0xa5a5a5a5;
  assert(run(0x1000684c));
  assert(cpu.pc==c.lr && cpu.word==0x4e800020 && !cpu.error);
  assert((cpu.loadVec(0)==Vec{0x8001f001,0xff021102,0x03041314,0x05061516}));
  assert(cpu.loadVec(13)==right && c.flags==0xa5a5a5a5 && !c.vscr_sat);
  puts("PASS 8241FAC4 / 1000684C: vmrghh v0,v0,v13 then blr");

  // Every operand combination, including vd == va == vb, for both halves.
  for (unsigned d=0;d<32;++d) for (unsigned a=0;a<32;++a)
    for (unsigned b=0;b<32;++b) for (unsigned half=0;half<2;++half) {
      cpu.storeVec(a,left);
      cpu.storeVec(b,right);
      Vec x=cpu.loadVec(a),y=cpu.loadVec(b);
      uint32_t op=0x1000004c | (d<<21) | (a<<16) | (b<<11) | (half<<8);
      assert(run(op));
      for (unsigned i=0;i<2;++i) {
        auto u=x[half*2+i],v=y[half*2+i];
        assert(c.v[d][i*2]==((u&0xffff0000) | (v>>16)));
        assert(c.v[d][i*2+1]==((u<<16) | (v&65535)));
      }
      if (d!=a) assert(cpu.loadVec(a)==x);
      if (d!=b) assert(cpu.loadVec(b)==y);
    }
  puts("PASS 65536 high and low halfword merges with aliased registers");

  auto check=[&](uint32_t op, Vec x, Vec y, Vec expect, bool sat=false, Vec z={}) {
    cpu.storeVec(1,x);
    cpu.storeVec(2,y);
    cpu.storeVec(31,z); // Also use the addend as the output.
    c.vscr_sat=0;
    assert(run(0x13e11000 | op));
    assert(cpu.loadVec(31)==expect && c.vscr_sat==sat);
  };
  Vec ones{1,1,1,1}, neg{~0u,~0u,~0u,~0u}, sign{0x80000000,0x80000000,0x80000000,0x80000000};
  check(0x180,neg,ones,ones);
  check(0x580,sign,sign,ones);
  check(0x680,ones,neg,{},true);
  check(0x780,sign,ones,sign,true);
  check(0x340,{0x7fff8000},{0x0001ffff},{0x7fff8000},true);
  check(0x640,{0xff000002},{0x00100003},{0xfef00000},true);
  check(0x480,{},ones,neg);
  check(0x482,neg,neg,neg); // vavguw needs a 33-bit sum.
  check(0x502,{0xfefdff80},{0x0100007f},{0x00ff0000});
  check(0x142,{0x80007fff},{0x0001ffff},{0x00017fff});
  check(0x302,{0x80ff7f00},{0x7f0000ff},{0x80ff00ff});
  check(0x446,ones,ones,neg);
  assert(c.flags==0xa5a5a585);
  check(0x746,sign,ones,{});
  assert(c.flags==0xa5a5a525);
  check(0x646,sign,ones,{0xffff0000,0xffff0000,0xffff0000,0xffff0000});
  assert(c.flags==0xa5a5a505);
  check(0x044,{0x80018001},{0x0011000f},{0x0003c000});
  check(0x344,{0x80018001},{0x0011000f},{0xc000ffff});
  check(0x1c4,{1,0x80000000,0,3},{0,0,0,1},{3,0,0,6});
  check(0x2c4,{1,0x80000000,0,3},{0,0,0,1},{0,0xc0000000,0,1});
  check(0x2c4,left,{},left);
  check(0x208,{0x02ff03fe},{0x04000500},{0x0008000f});
  check(0x108,{0x02ff03fe},{0x00040005},{0xfffcfff6});
  check(0x348,{0xfffe0003},{0x00040005},{0xfffffff8});
  check(0x048,{0xfffeffff},{0x0004ffff},{0xfffe0001});
  constexpr unsigned vc=31<<6;
  check(vc|0x20,{0x80000001},{0x80004000},{0x7fff0000},true);
  check(vc|0x21,{0x80000001},{0x80004000},{0x7fff0001},false,{0xffff0000});
  check(vc|0x22,{0xffff0001},{0xffff0003},{0x00010004},false,{1});
  check(vc|0x24,{0xff010101},{0xff020304},{65034});
  check(vc|0x25,{0xff010101},{0xff020304},{uint32_t(-246)});
  check(vc|0x26,{0xffffffff},{0xffffffff},{0xfffc0003},false,{1});
  check(vc|0x27,{0xffffffff},{0xffffffff},{0xffffffff},true);
  check(vc|0x28,{0x80008000},{0x80008000},{0x80000000});
  check(vc|0x29,{0x80008000},{0x80008000},{0x7fffffff},true);
  check(0x688,{1,2,3,4},{9,10,11,12},{0,13,0,19});
  check(0x788,{1,2,3,4},{9,10,11,12},{0,0,0,22});
  check(0x608,neg,neg,neg,true);
  check(0x648,{0x8000ffff},{0x80000000},{0x80000000},true);
  check(0x708,{0xff80017f},{4},{3});
  check(0x30e,{0xffff0000,0x8000ff00},{0x010000ff,0xffffffff},{0xfc0003e0,0,0x801fffff,0});
  check(0x34e,{},{0xfc0003e0,0x801fffff},{0xff1f0000,0x00001f00,0xff00001f,0xff1f1f1f});
  check(0x3ce,{},{0,0,0xfc0003e0,0x801fffff},{0xff1f0000,0x00001f00,0xff00001f,0xff1f1f1f});

  auto before=cpu.loadVec(31);
  for (unsigned reserved : {0x23,0x2d,0x7e3,0x7ed}) {
    assert(!run(0x13e11000|reserved));
    assert(cpu.pc==bus.start && cpu.error && cpu.loadVec(31)==before);
  }
  puts("PASS VMX integer lane widths, CR6, SAT, shifts, products, reductions, pixels and reserved codes");
}

int main() {
  memory_test::test();
  memory_test::testFaults();
  memory_test::testSharedQueues();
  memory_test::testAudioCallback();
  memory_test::testElementTransfers();
  memory_test::testPointerFault();
  testIntegerVectors();
  testPackedVectors();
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
  // Wrapping word masks select bits from both copies of the word.
  for (unsigned op : {20u,21u,23u}) {
    c.r[7]=32;
    c.r[9]=0x1234567892345678ull;
    c.r[10]=~uint64_t(0);
    unsigned ins=(op<<26)|(9<<21)|(10<<16)|((op==23?7:0)<<11)|(24<<6)|(7<<1)|1;
    assert(run({ins,0x4e800020}));
    assert(c.r[10]==(op==20?0x9234567892ffff78ull:0x9234567892000078ull));
    assert(c.cr()>>28==8);
  }
  puts("PASS wrapping rlwimi / rlwinm / rlwnm and CR0");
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
  return 0;
}
