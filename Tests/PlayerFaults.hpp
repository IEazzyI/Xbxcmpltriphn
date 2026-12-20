#pragma once
#include "../Engine/GuestTrace.hpp"

namespace memory_test {
struct FaultBus : Bus {
  using W=uint32_t;
  static constexpr W lr=0x83479920, slot=0x82000000, output=slot+0x80;
  using Hook=W (*)(Context*,W,bool,W);
  Context& ctx;
  Hook hook;
  forge::GuestTrace trace{};
  unsigned attempted=0, stores=0;
  bool fetch(W address,W& word) {
    // Synthetic call: read zero into r10, set r11 to zero, execute the
    // reported store. A handler may redirect to a separate return path.
    if (address==lr-4) word=0x48000001|((pc-8-(lr-4))&0x03fffffc);
    else if (address==pc-8) word=0x81440000; // lwz r10,0(r4)
    else if (address==pc-4) word=0x39600000; // li r11,0
    else if (address==pc+0x40) word=0x3860002a;
    else if (address==pc+0x44) word=0x4e800020;
    else if (address==pc+0x50) word=0x80600000;
    else if (address==pc+0x60) word=0xbbc40000; // lmw r30,0(r4)
    else if (address==pc+0x70) word=0;
    else return Bus::fetch(address,word);
    return true;
  }
  bool write(W p,unsigned n,uint64_t value) {
    ++stores;
    return Bus::write(p,n,value);
  }
  W resumeDataFault(W at,W,bool exhausted) {
    if (!fault.accessViolation) return 0;
    if (!exhausted && hook) ++attempted;
    trace.source=UINT32_MAX;
    return fault.dispatch(&ctx,hook,at,exhausted);
  }
};

static void testFaults() {
  using W=uint32_t;
  constexpr W pc=FaultBus::pc,lr=FaultBus::lr;
  Mapping m;
  m.local.pages[0]=rw;
  m.local.pages[1]=guard;
  Context c;
  c.r[3]=0x55;
  c.r[4]=FaultBus::slot;
  c.r[9]=0xfedcba9812345678ull;
  c.r[10]=c.r[11]=0xffffffff;
  FaultBus bus{{{&m}},c,[](Context* state,W at,bool store,W addr)->W {
    assert(store && addr==0 && at==FaultBus::pc && state->lr==FaultBus::lr);
    assert(!state->r[10] && !state->r[11] && state->r[9]==0xfedcba9812345678ull);
    return 0;
  }};
  forge::PowerPC<Context,FaultBus> cpu{c,bus};
  auto start=[&] {
    bus.fault={};
    bus.attempted=bus.stores=0;
    return cpu.run(lr-4,lr);
  };
  assert(!start() && cpu.pc==pc && cpu.word==0x7d2a592e && cpu.error);
  assert(bus.stores==1 && bus.attempted==1 && !m.bytes[0] && !m.bytes[0x80]);
  char report[384];
  bus.fault.describe(report,c,cpu.word,cpu.error);
  assert(std::strstr(report,"Запись 4 Б • 00000000\nДоступ к странице запрещён") &&
         std::strstr(report,"r10 00000000 + r11 00000000\nLR 83479920") &&
         std::strstr(report,"Игра не обработала исключение"));
  auto trace=bus.trace.report(c);
  assert(trace.find("8347991C>8384C6C8 00000055 82000000")!=std::string::npos);
  assert(trace.find("8384C6C8 81440000 00000055 00000000 FFFFFFFF [82000000]")!=std::string::npos);
  assert(trace.find("8384C6CC 39600000 00000055 00000000 00000000")!=std::string::npos);
  assert(trace.find("8384C6D0")==std::string::npos);
  puts("PASS 8384C6D0 / 7D2A592E, LR 83479920, r10+r11=0: guest rejected, zero protected, caller and load recorded");

  bus.hook=[](Context* state,W at,bool,W)->W { state->r[10]=FaultBus::output; return at; };
  assert(start() && cpu.pc==lr && !cpu.error && !bus.fault.detail && bus.attempted==1);
  assert(bus.stores==2 && !std::memcmp(m.bytes+0x80,"\x12\x34\x56\x78",4));
  assert(m.low.pages[0]==guard && !m.bytes[0]);
  bus.hook=[](Context* state,W at,bool,W)->W { state->r[3]=11; return at+0x40; };
  c.r[9]=0;
  assert(start() && cpu.pc==lr && c.r[3]==42 && bus.attempted==1 && bus.stores==1);
  assert(!cpu.error && !bus.fault.detail && m.bytes[0x80]==0x12);
  puts("PASS handler-corrected GPR and retried stwx, handler-directed continuation with no write to address 0");

  bus.hook=[](Context*,W at,bool,W)->W { return at; };
  assert(!start() && bus.attempted==1 && bus.stores==2 && cpu.pc==pc && bus.fault.delivery);
  bus.hook=[](Context*,W at,bool,W)->W { return at+1; };
  assert(!start() && bus.attempted==1 && bus.stores==1 && cpu.pc==pc && bus.fault.delivery);
  bus.hook=nullptr;
  assert(!start() && !bus.attempted && bus.stores==1 && bus.fault.delivery);
  bus.fault={};
  bus.hook=[](Context*,W at,bool store,W addr)->W {
    assert(!store && at==FaultBus::pc+0x50 && addr==0);
    return FaultBus::lr;
  };
  assert(cpu.run(pc+0x50,lr) && bus.attempted==1 && !cpu.error);
  assert(!cpu.run(pc+0x70,lr) && bus.attempted==1 && !bus.fault.detail);
  c.r[4]=FaultBus::slot+0xffc;
  c.r[30]=0x11223344;
  bus.hook=[](Context* state,W,bool store,W addr)->W {
    assert(!store && addr==FaultBus::slot+4096 && state->r[30]==0x11223344);
    return 0;
  };
  assert(!cpu.run(pc+0x60,lr) && c.r[30]==0x11223344 && bus.attempted==2);
  assert(!bus.write(0x7fc80100,1,0) && !bus.resumeDataFault(pc,0,false) && bus.attempted==2);
  puts("PASS bounded retries, invalid handler PC, missing hook, load fault, no partial GPR updates and no MMIO dispatch");

  for (W i=0;i<128;++i) {
    bus.trace.returned(i,lr,0,0xc0000017,"NtAllocateVirtualMemory");
    bus.trace.loaded(i*4);
    bus.trace.executed(0x82341000+i*4,0x48000009,pc,c);
  }
  trace=bus.trace.report(c);
  assert(trace.size()<3600 && trace.find("82341000")==std::string::npos &&
         trace.find("82341180")!=std::string::npos && trace.find("823411FC")!=std::string::npos &&
         trace.find("0000007F 83479920 00000000>C0000017 NtAllocateVirtualMemory")!=std::string::npos);
  assert(bus.trace.steps.count==32 && bus.trace.calls.count==6 && bus.trace.imports.count==6);
  assert(forge::GuestTrace{}.report(c).find("NtAllocate")==std::string::npos);
  puts("PASS per-invocation trace bounds and import results");
}
}  // namespace memory_test
