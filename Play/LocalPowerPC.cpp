#include "../Engine/PowerPC.hpp"

// Exercise the same interpreter in Pulse and the in-app startup check. These
// tiny programs have a private 64 KiB RAM and no guest OS or host callbacks.
namespace {
struct LocalContext {
  uint64_t r[32]{}, lr=0xbcbcbcbc, ctr=0, msr=0;
  uint32_t flags=0, vrsave=0, fps=0;
  uint8_t xer_ca=0, xer_ov=0, xer_so=0, count=0;
  double f[32]{};
  uint32_t v[128][4]{};
  uint32_t vscr_vec[4]{};
  uint8_t vscr_sat=0;
  uint32_t cr() const { return flags; }
  void set_cr(uint32_t value) { flags=value; }
  uint32_t xer() const {
    return (uint32_t(xer_so)<<31)|(uint32_t(xer_ov)<<30)|(uint32_t(xer_ca)<<29)|count;
  }
  void set_xer(uint32_t v) { xer_so=v>>31; xer_ov=(v>>30)&1; xer_ca=(v>>29)&1; count=v&127; }
  uint32_t fpscr_value() const { return fps; }
  void set_fpscr_value(uint32_t value) { fps=value; }
};
struct LocalBus {
  const uint8_t* code;
  uint32_t length;
  uint8_t* ram;
  unsigned polls=0;
  bool read(uint32_t p,unsigned n,uint64_t& v) {
    if (p>65536-n) return false;
    v=0;
    for (unsigned i=0;i<n;++i) v=(v<<8)|ram[p+i];
    return true;
  }
  bool fetch(uint32_t p,uint32_t& op) {
    p-=0x82000000;
    if (p>=length || length-p<4) return false;
    std::memcpy(&op,code+p,4);
    op=__builtin_bswap32(op);
    return true;
  }
  bool write(uint32_t p,unsigned n,uint64_t v) {
    if (p>65536-n) return false;
    for (unsigned i=0;i<n;++i) ram[p+n-i-1]=uint8_t(v>>(8*i));
    return true;
  }
  bool exchange(uint32_t p,unsigned n,uint64_t old,uint64_t v,bool& ok) {
    uint64_t before;
    if (!read(p,n,before)) return false;
    ok=before==old;
    return !ok || write(p,n,v);
  }
  bool poll(uint32_t) { return ++polls<=64; }
  bool system(uint32_t) { return false; }
  uint64_t ticks() { return polls*1024; }
};
}

extern "C" uint32_t forge_interpret(const uint8_t* code,uint32_t length,
                                    uint64_t* regs,uint8_t* ram) {
  if (!code || !regs || !ram || !length || length>65536 || (length&3)) return 3;
  LocalContext ctx;
  LocalBus bus{code,length,ram};
  std::memcpy(ctx.r,regs,sizeof(ctx.r));
  forge::PowerPC<LocalContext,LocalBus> cpu{ctx,bus};
  if (!cpu.run(0x82000000,uint32_t(ctx.lr))) return bus.polls>64?1:3;
  std::memcpy(regs,ctx.r,sizeof(ctx.r));
  return 0;
}
