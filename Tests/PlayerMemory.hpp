#pragma once
#include "../Engine/GuestMemory.hpp"

// Model the different local page tables over a shared physical allocation.
// Use two pages of storage. The test's window bases and 4K skew match Xenia.
namespace memory_test {
enum class Page { kNoAccess, kReadOnly, kReadWrite };
enum class Kind { kGuestVirtual, kGuestPhysical };
enum State { empty, reserved, guard, ro, rw };

struct Heap {
  uint32_t base, origin;
  State pages[2]{empty,empty};
  Kind kind=Kind::kGuestPhysical;
  Heap(uint32_t b,uint32_t offset):base(b),origin(offset) {}
  uint32_t heap_base() const { return base; }
  uint32_t heap_size() const { return 8192-origin; }
  Kind heap_type() const { return kind; }
  unsigned index(uint32_t addr) const { return (addr-base+origin)/4096; }
  bool IsPageCommitted(uint32_t addr) const { return pages[index(addr)]>=guard; }
  virtual bool IsRangeUnallocated(uint32_t addr,unsigned n) {
    return pages[index(addr)]==empty && pages[index(addr+n-1)]==empty;
  }
  Page QueryRangeAccess(uint32_t addr,uint32_t end) const {
    if (addr<base || end<addr || end-base>=heap_size()) return Page::kNoAccess;
    State a=pages[index(addr)], b=pages[index(end)];
    if (a<ro || b<ro) return Page::kNoAccess;
    return a==rw && b==rw ? Page::kReadWrite : Page::kReadOnly;
  }
};
struct Physical : Heap {
  using Heap::Heap;
  // Like Xenia, the virtual call includes the parent allocation.
  bool IsRangeUnallocated(uint32_t,unsigned) override { return false; }
};

struct Mapping {
  Physical a{0xa0000000,0}, c{0xc0000000,0}, e{0xe0000000,4096}, gpu{0x7f000000,0};
  Heap parent{0,0}, local{0x82000000,0}, low{0,0};
  alignas(8) uint8_t bytes[8192]{};
  uint32_t last=0, reg=0;
  struct Device {
    uint32_t address=0x7fc80000u, mask=0xffff0000u;
    void* callback_context;
    uint32_t (*read)(void*,void*,uint32_t)=[](void*,void* p,uint32_t){return *static_cast<uint32_t*>(p);};
    void (*write)(void*,void*,uint32_t,uint32_t)=[](void*,void* p,uint32_t,uint32_t v){*static_cast<uint32_t*>(p)=v;};
  } device{0x7fc80000u,0xffff0000u,&reg};
  Mapping() {
    local.kind=low.kind=Kind::kGuestVirtual;
    low.pages[0]=low.pages[1]=guard;
  }
  Device* LookupVirtualMappedRange(uint32_t addr) {
    return (addr&device.mask)==device.address ? &device : nullptr;
  }
  Heap* GetPhysicalHeap() { return &parent; }
  Heap* LookupHeap(uint32_t addr) {
    Heap* heaps[]={&a,&c,&e,&gpu,&local,&low};
    for (auto* h:heaps) if (addr-h->base<h->heap_size()) return h;
    return nullptr;
  }
  Page QueryRangeAccess(uint32_t addr,unsigned n) {
    auto* h=LookupHeap(addr);
    return h ? h->QueryRangeAccess(addr,addr+n-1) : Page::kNoAccess;
  }
  uint32_t GetPhysicalAddress(uint32_t addr) {
    Heap* h=LookupHeap(addr);
    assert(h && h->kind==Kind::kGuestPhysical);
    return addr-h->base+h->origin;
  }
  uint8_t* TranslateVirtual(uint32_t addr) {
    assert(QueryRangeAccess(addr,1)!=Page::kNoAccess);
    last=addr;
    auto* h=LookupHeap(addr);
    return bytes+(addr-h->base)+h->origin;
  }
};

struct Bus : forge::GuestMemory<Mapping> {
  static constexpr uint32_t pc=0x8384c6d0, stwx=0x7d2a592e;
  bool fetch(uint32_t address,uint32_t& word) {
    if (address==pc) word=stwx;
    else if (address==pc+4) word=0x4e800020;
    else return false;
    return true;
  }
  bool poll(uint32_t) { return true; }
  bool system(uint32_t) { return false; }
  uint64_t ticks() { return 0; }
};

static void test() {
  Mapping m;
  Context c;
  Bus bus{{&m}};
  forge::PowerPC<Context,Bus> cpu{c,bus};
  c.lr=0x82000040;
  c.r[9]=0xdeadbeef12345678ull;
  c.r[10]=0xffffffffa0001000ull;
  c.r[11]=0x34;
  // 0.5.5 would stop because the A window has no local entry.
  m.e.pages[1]=m.parent.pages[1]=rw;
  assert(m.QueryRangeAccess(0xa0001034,4)==Page::kNoAccess);
  assert(cpu.run(Bus::pc,c.lr) && cpu.pc==c.lr && !cpu.error);
  assert(m.last==0xe0000034 && !std::memcmp(m.bytes+0x1034,"\x12\x34\x56\x78",4));
  assert(c.r[10]==0xffffffffa0001000ull && c.r[11]==0x34 && c.r[9]==0xdeadbeef12345678ull);
  uint64_t v=0;
  assert(bus.read(0xc0001034,4,v) && v==0x12345678);
  assert(bus.read(0x7f001034,4,v) && v==0x12345678);
  bool exchanged=false;
  assert(bus.exchange(0xc0001034,4,v,0xff11cc22,exchanged) && exchanged);
  assert(bus.read(0xe0000034,4,v) && v==0xff11cc22);
  assert(bus.exchange(0xa0001034,4,0,1,exchanged) && !exchanged);
  puts("PASS 8384C6D0 / 7D2A592E: stwx r9,r10,r11, big-endian readback, physical aliases and CAS");

  // An explicit local restriction always wins, even with writable backing.
  for (auto state : {ro,reserved,guard}) {
    m.a.pages[1]=state;
    assert(!cpu.run(Bus::pc,c.lr) && cpu.pc==Bus::pc && cpu.word==Bus::stwx);
    assert(bus.fault.address==0xa0001034 && bus.fault.width==4 && bus.fault.store);
    assert(!std::memcmp(m.bytes+0x1034,"\xff\x11\xcc\x22",4));
    char report[384];
    bus.fault.describe(report,c,cpu.word,cpu.error);
    assert(std::strstr(report,"Запись 4 Б • A0001034") &&
           std::strstr(report,"r10 A0001000 + r11 00000034") && std::strstr(report,"LR 82000040"));
    if (state==ro) assert(std::strstr(report,"только для чтения"));
  }
  m.a.pages[1]=empty;
  for (auto state : {empty,ro,reserved,guard}) {
    m.parent.pages[1]=state;
    assert(!bus.write(0xa0001034,4,0));
    assert(!bus.exchange(0xc0001034,4,v,0,exchanged));
  }
  m.parent.pages[1]=rw;
  m.e.pages[1]=ro;
  assert(bus.read(0xa0001034,4,v) && v==0xff11cc22);
  assert(!bus.write(0xa0001034,4,0));
  m.e.pages[1]=empty;
  assert(!bus.write(0xa0001034,4,0));
  assert(!bus.write(0x82001034,4,0)); // XEX or virtual memory never aliases RAM.
  assert(!bus.write(0xfffffffe,4,0) && !bus.read(0xffffffff,8,v));
  assert(!bus.write(0,4,0) && !bus.read(0x1000,4,v));
  assert(!bus.write(0x7fc80100,2,1));
  assert(bus.write(0x7fc80100,4,0x10203040) && m.reg==0x10203040);
  assert(bus.read(0x7fc80100,4,v) && v==0x10203040);
  assert(!bus.exchange(0x7fc80100,4,v,7,exchanged) && m.reg==0x10203040);
  puts("PASS read-only, guard, reserve, unallocated, unmapped, overflow, MMIO and fault report");

  m.a.pages[0]=m.parent.pages[0]=rw;
  m.e.pages[1]=rw;
  std::memset(m.bytes,0xa5,sizeof(m.bytes));
  assert(bus.write(0xc0000ffd,8,0x0102030405060708ull));
  assert(m.bytes[0xffc]==0xa5 && m.bytes[0x1005]==0xa5);
  assert(bus.read(0xc0000ffd,8,v) && v==0x0102030405060708ull);
  m.parent.pages[1]=ro;
  assert(!bus.write(0xc0000ffe,4,0));
  assert(bus.read(0xc0000ffd,8,v) && v==0x0102030405060708ull);
  puts("PASS split-page transfers and rejection before a partial store");
}
}  // namespace memory_test
