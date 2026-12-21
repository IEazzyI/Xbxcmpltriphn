#include "../Play/StaticCompiler.hpp"
#include "PlayerTestBus.hpp"
#include <fstream>
#include <random>
#include <cassert>
#include <cstdio>

using namespace forge::aot;
constexpr W base=0x82000000u;
static void store(std::vector<uint8_t>& data,W at,W word) {
  word=__builtin_bswap32(word);
  std::memcpy(data.data()+at,&word,4);
}
static auto header() {
  std::vector<uint8_t> data(4096);
  store(data,0,0x58455832); store(data,8,4096); store(data,16,0x100); store(data,20,3);
  store(data,24,0x10100); store(data,28,base);
  store(data,32,0x10201); store(data,36,base);
  store(data,40,0x40006); store(data,44,0x60);
  store(data,0x60,0x003b8d49); store(data,0x6c,0x5553088c);
  store(data,0x104,65536); store(data,0x210,base);
  store(data,0x280,1); store(data,0x284,0x11);
  return data;
}
struct TestBus : InstructionBus {
  const View* image=nullptr;
  unsigned fired=0, locks=0, releases=0;
  void interrupts(bool enabled) { enabled ? ++releases : ++locks; }
  template<class C> W compiled(C& cpu,W stop,W& next,unsigned& retired) {
    auto kind=image->run(cpu,stop,next,retired);
    if (kind==Native) fired++;
    return kind;
  }
};

#ifdef VERIFY_NATIVE
extern "C" const W fixture[];
#endif

int main(int argc,char** argv) {
  std::vector<uint8_t> bytes(65536);
  std::vector<W> ops={0x3860ffed,0x3863fffe,0x3ce08001,0x3d03ffff,0x7d8802a6,
                      0x7d8902a6,0x7d8803a6,0x7d8903a6,0x7c632378,0x7c632038,
                      0x7c6320f8,0x7c632278,0x7c632078,0x5464801e,0x5464003e,
                      0x4e800020,0x4e800021,0x4e800420,0x4e800421,0x48000005,
                      0x4bfffff8,0x4bffffff,0x48000012,0x4200fff0,0x41820014};
  for (W op:{24,25,26,27}) ops.push_back((op<<26)|0x648001);
  for (W x:{266,40,235,233,28,60,124,316,444,922,954,986,26,58})
    ops.push_back(0x7c642800|(x<<1));
  for (W field=0;field<8;field++) for (W wide=0;wide<2;wide++) {
    W f=(field<<23)|(wide<<21);
    for (W op:{0x280480ab,0x2c0480ab,0x7c042800,0x7c042840}) ops.push_back(op|f);
  }
  for (W bo=0;bo<32;bo++) {
    W choice=(bo<<21)|((31-bo)<<16)|(bo&1);
    ops.push_back(0x4000fff0|choice);
    ops.push_back(0x4c000020|choice);
  }
  for (W i=0;i<ops.size();i++) store(bytes,8*i,ops[i]);
  W offset=4096;
  // register-only leaf, inline memory stores/loads, conditional back edge, return
  for (W word:{0x38600000u,0x3880000au,0x7c8903a6u,0x38630001u,0x4200fffcu,
               0x90600080u,0x80a00080u,0x4e800020u})
    { store(bytes,offset,word); offset+=4; }
  auto xex=header();
  W hints[]={base+4096,base+8,0,base+1};
  auto result=compile(Module::parse(xex,bytes.size()),bytes,hints);
  View view;
  assert(!view.open(result.data(),result.size()*4-1));
  assert(view.open(result.data(),result.size()*4));
  assert(view.matches(0x5553088c,0x003b8d49,base,base));
  assert(!view.matches(0x5553088c,0x6f6ead36,base,base));
  assert(view.h.hints==2 && view.at(1024+5).route==Memory);
  for (W i=0;i<ops.size();i++) assert(view.at(i*2).route>=Native);
  store(xex,0x284,0x13);
  try { Module::parse(xex,bytes.size()); assert(false); } catch (const std::runtime_error&) {}
  store(xex,0x280,0xffffffff);
  try { Module::parse(xex,bytes.size()); assert(false); } catch (const std::runtime_error&) {}
  Context c{};
  TestBus bus{{{c},base},&view};
  std::memcpy(bus.data,bytes.data(),sizeof(bus.data));
  forge::PowerPC<Context,TestBus> cpu{c,bus};
  cpu.pc=base+4096;
  cpu.word=0x38600000;
  W next=0; unsigned retired=1;
  assert(view.run(cpu,cpu.pc+4,next,retired)==Slow);
  bus.data[4103]^=1;
  assert(view.run(cpu,0,next,retired)==Slow);
  bus.data[4103]^=1;
  cpu.word^=1;
  assert(view.run(cpu,0,next,retired)==Slow);
  cpu.word=0x7c000000|(13<<21)|(178<<1);
  c.msr=0x9030; c.r[13]=0x73000002;
  assert(cpu.step(next) && c.msr==0x1032 && bus.locks==1);
  assert(cpu.step(next) && bus.locks==1);
  c.r[13]=0x9030;
  assert(cpu.step(next) && c.msr==0x9030 && bus.releases==1);
  puts("PASS XEX2 bounds, profile selection, stale block rejection and MSR critical section");
#ifdef VERIFY_NATIVE
  (void)argc; (void)argv;
  assert(!std::memcmp(fixture,result.data(),result.size()*4));
  assert(view.open(fixture,result.size()*4));
  std::mt19937_64 rng(0x12345);
  for (W i=0;i<ops.size();++i) for (W trial=0;trial<64;trial++) {
    c=Context{};
    for (auto& r:c.r) r=rng();
    c.lr=rng(); c.ctr=trial<3 ? trial : rng(); c.flags=W(rng()); c.xer_so=trial&1;
    if (trial<4) c.r[4]=c.r[5]=trial;
    Context expected=c;
    InstructionBus plain{{expected},base};
    forge::PowerPC<Context,InstructionBus> ref{expected,plain};
    cpu.pc=ref.pc=base+8*i; cpu.word=ref.word=ops[i];
    W actual=cpu.pc+4,want=actual;
    assert(ref.step(want));
    assert(view.run(cpu,0,actual,retired)==Native && retired==1);
    if (actual!=want || c.lr!=expected.lr || c.ctr!=expected.ctr ||
        c.flags!=expected.flags || std::memcmp(c.r,expected.r,sizeof(c.r))) {
      std::fprintf(stderr,"AOT mismatch %08X trial %u pc %08X/%08X cr %08X/%08X\n",
                   ops[i],trial,actual,want,c.flags,expected.flags);
      return 1;
    }
  }
  c=Context{}; c.lr=base+0x8000;
  assert(cpu.run(base+4096,W(c.lr)) && bus.fired>=12 && c.r[3]==10 && c.r[5]==10);
  std::printf("PASS %zu ARM64 register and branch comparisons, mixed loop and RAM\n",ops.size()*64);
#else
  assert(argc==2);
  std::ofstream file(argv[1],std::ios::binary);
  file.write(reinterpret_cast<const char*>(result.data()),result.size()*4);
  assert(file.good());
#endif
}
