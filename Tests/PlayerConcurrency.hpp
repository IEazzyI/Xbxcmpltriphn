#pragma once
#include "../Engine/AudioCallback.hpp"
#include <thread>
#include <memory>

namespace memory_test {
// Test-only mapping with no shared "last translation" field written by readers.
struct ConcurrentMemory : Mapping {
  uint8_t* TranslateVirtual(uint32_t p) {
    auto* h=LookupHeap(p);
    assert(h && QueryRangeAccess(p,1)!=Page::kNoAccess);
    return bytes+(p-h->base)+h->origin;
  }
};

static void testSharedQueues() {
  using W=uint32_t;
  using U=uint64_t;
  ConcurrentMemory memory;
  auto shared=std::make_unique<forge::Reservations>();
  memory.local.pages[0]=memory.local.pages[1]=rw;
  constexpr W address=0x82000100;
  using View=forge::GuestMemory<ConcurrentMemory>;
  View reader{&memory,{},shared.get()}, writer{&memory,{},shared.get()};
  U old=0,v=0;
  bool ok=false;
  for (unsigned width:{1u,2u,4u,8u}) {
    constexpr U pattern=0x123456789abcdef0ull;
    for (W misalignment=0;misalignment<8;++misalignment) {
      assert(writer.write(address+misalignment,width,pattern));
      auto expected=pattern&(~U(0)>>(64-width*8));
      assert(reader.read(address+misalignment,width,v) && v==expected);
      for (unsigned i=0;i<width;++i)
        assert(memory.bytes[0x100+misalignment+i]==uint8_t(expected>>(8*(width-i-1))));
    }
  }
  for (unsigned width:{4u,8u}) {
    assert(writer.write(address,width,0x40001000));
    assert(reader.reserve(address,width,old) && old==0x40001000);
    assert(writer.write(address,width,0x3f800000) && writer.write(address,width,old));
    assert(reader.exchange(address,width,old,0x9999,ok) && !ok);
    assert(reader.read(address,width,v) && v==old);
    assert(reader.reserve(address,width,old));
    assert(writer.write(address+124,4,99));
    assert(reader.exchange(address,width,old,0,ok) && !ok);
    assert(reader.reserve(address,width,old));
    assert(writer.write(address+128,4,11));
    assert(reader.exchange(address,width,old,old,ok) && ok);
    assert(reader.exchange(address,width,old,old,ok) && !ok);
    assert(reader.reserve(address,width,old) && writer.reserve(address,width,v));
    assert(writer.exchange(address,width,v,v,ok) && ok);
    assert(reader.exchange(address,width,old,42,ok) && !ok);
  }
  assert(reader.reserve(address,4,old));
  assert(writer.write(address-1,2,0x0040));
  assert(reader.exchange(address,4,old,0,ok) && !ok);
  assert(!reader.reserve(address+1,4,v));
  assert(!reader.reserve(0,4,v) && reader.fault.accessViolation);
  assert(!reader.reserve(0x7fc80100,4,v) && memory.reg==0);
  memory.e.pages[1]=memory.parent.pages[1]=rw;
  assert(writer.write(0xe0000000,4,77) && reader.reserve(0xc0001000,4,old));
  assert(writer.write(0xa0001004,4,1));
  assert(reader.exchange(0xc0001000,4,old,22,ok) && !ok);
  assert(reader.read(0xe0000000,4,v) && v==77);
  puts("PASS shared 32/64-bit reservations, address reuse, neighboring writes, split stores, physical aliases, endian transfers");

  // Execute real reserve/store-conditional instructions in separate interpreter
  // contexts, alternating their steps. A stale SC must clear CR0.EQ.
  Bus one{{&memory,{},shared.get()}}, two{{&memory,{},shared.get()}};
  Context r1,r2;
  forge::PowerPC<Context,Bus> cpu1{r1,one},cpu2{r2,two};
  r1.r[1]=r2.r[1]=address;
  W next=0;
  for (W bit:{0u,128u}) {
    cpu1.word=cpu2.word=0x7cc00828|bit;
    assert(cpu1.step(next) && cpu2.step(next));
    cpu1.word=cpu2.word=0x7cc0092d|bit;
    assert(cpu2.step(next) && (r2.cr()>>28)==2);
    r1.r[6]=0x1337f00d;
    assert(cpu1.step(next) && !(r1.cr()>>28));
  }
  assert(writer.write(address,4,0));
  auto increment=[&] {
    View view{&memory,{},shared.get()};
    for (int i=0;i<3000;++i) {
      bool success=false;
      for (unsigned tries=0;!success;++tries) {
        assert(tries<1000000);
        U value=0;
        assert(view.reserve(address,4,value));
        assert(view.exchange(address,4,value,value+1,success));
      }
    }
  };
  std::thread threads[4];
  for (auto& thread:threads) thread=std::thread(increment);
  for (auto& thread:threads) thread.join();
  assert(reader.read(address,4,v) && v==12000);
  puts("PASS lwarx/stwcx. and ldarx/stdcx. between CPUs, 12000 concurrent queue updates");
}

static void testAudioCallback() {
  std::atomic<bool> live{true},other{true},entered{false};
  std::thread worker([&] {
    assert(!forge::AudioCallback::current());
    {
      forge::AudioCallback scope(live);
      assert(forge::AudioCallback::current() && !forge::AudioCallback::cancelled());
      entered.store(true);
      while (live.load()) std::this_thread::yield();
      assert(forge::AudioCallback::cancelled());
      {
        forge::AudioCallback nested(other);
        assert(!forge::AudioCallback::cancelled());
      }
      assert(forge::AudioCallback::cancelled());
    }
    assert(!forge::AudioCallback::current() && !forge::AudioCallback::cancelled());
  });
  while (!entered.load()) std::this_thread::yield();
  live.store(false);
  assert(!forge::AudioCallback::current() && !forge::AudioCallback::cancelled());
  worker.join();
  puts("PASS mixer stop is local to the active callback, join and next session unaffected");
}

static void testElementTransfers() {
  Context c;
  Ram bus{c};
  forge::PowerPC<Context,Ram> cpu{c,bus};
  constexpr uint32_t data[]={0x40082f54,0x3f800000,0x40018980,0x400ba5f0};
  for (unsigned i=0;i<4;++i) assert(bus.write(0x400+4*i,4,data[i]));
  uint32_t next=0;
  for (uint32_t opcode:{0x7c00000eu,0x7c00004eu,0x7c00008eu,0x1000008fu}) {
    for (unsigned i=0;i<16;++i) {
      unsigned dest=(opcode>>26)==4 ? 111 : 15;
      cpu.storeVec(dest,{});
      c.r[4]=0x400+i;
      cpu.word=opcode|(15u<<21)|(4u<<11);
      assert(cpu.step(next));
      auto result=cpu.loadVec(dest);
      for (unsigned j=0;j<4;++j) assert(result[j]==data[j]);
    }
  }
  for (unsigned i=0;i<16;++i) {
    std::memset(bus.data+0x500,0xa5,16);
    c.r[4]=0x500+i;
    cpu.word=0x1000018f|(15u<<21)|(4u<<11);
    assert(cpu.step(next));
    for (unsigned j=0;j<4;++j) {
      uint64_t value;
      assert(bus.read(0x500+4*j,4,value) && value==(j==i/4?data[j]:0xa5a5a5a5));
    }
  }
  puts("PASS Xenon VMX/VMX128 element loads and narrow stores with adjacent floats and pointers");
}

static void testPointerFault() {
  // Only PC and effective address are known from the device log. The load
  // and register choice below are synthetic, not a disassembly of the game.
  Mapping memory;
  memory.local.pages[0]=rw;
  Bus view{{&memory}};
  Context c;
  c.r[28]=0x3f800000;
  forge::PowerPC<Context,Bus> cpu{c,view};
  cpu.pc=0x836add14;
  cpu.word=0x807c0004; // lwz r3,4(r28)
  uint32_t next=cpu.pc+4;
  assert(!cpu.step(next) && view.fault.address==0x3f800004);
  char detail[384];
  view.fault.describe(detail,c,cpu.word,cpu.error);
  assert(std::strstr(detail,"r28 3F800000 + 4"));
  forge::GuestTrace trace;
  trace.loadedGpr(28,cpu.pc-4,0x40002ea0,uint32_t(c.r[28]));
  auto message=trace.report(c,cpu.word);
  assert(message.find("r28 • PC 836ADD10 [40002EA0] = 3F800000")!=std::string::npos);
  assert(!view.write(0x1337f031,4,22));
  puts("PASS invalid guest addresses stay protected, full register and load-source report");
}
} // namespace memory_test
