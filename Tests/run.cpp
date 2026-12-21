#include "Power.hpp"
#include <array>
#include <cstdio>
int main(int argc,char** argv){
  alignas(128) std::array<u8,4096> ram{};
  rp::Host h{ram};
  PPCContext c{};
  c.lr=0xfffffffcu;
  c.f2.f64=12.25;
  c.f3.f64=-10.75;
  c.v1.u32[0]=1977;
  rp::run(c,h,rp::entry(),0xfffffffcu,1024);
  if(argc==2){
    if(c.f1.f64!=1.5 || c.v1.u32[0])return 1;
    std::puts("PASS ReXGlue VMX + floating point");
    return 0;
  }
  if(c.r3.u64!=55||c.r5.u64!=55||c.ctr.u64||ram[128]||ram[129]||ram[130]||ram[131]!=55)return 2;
  try{rp::run(c,h,rp::entry(),0xfffffffcu,1);return 3;}catch(const rp::Limit&){}
  h.ram=h.ram.first(131);
  try{rp::run(c,h,rp::entry(),0xfffffffcu,1024);return 4;}catch(const rp::MemoryFault&){}
  std::puts("PASS ReXGlue loop result 55, big-endian RAM, budget and bounds");
}
