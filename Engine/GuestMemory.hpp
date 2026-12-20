#pragma once
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <type_traits>

namespace forge {

// Guest addresses only. Never put a host pointer, a memory dump or a file
// path into the message sent to the launcher.
struct DataFault {
  uint32_t address=0;
  unsigned width=0;
  bool store=false;
  const char* detail=nullptr;
  bool accessViolation=false;
  const char* delivery=nullptr;

  // The Xenia data fault hook runs a title's frame handlers, including any
  // register changes made via CONTEXT. Zero means nobody continued the fault.
  template<class Context,class Hook>
  uint32_t dispatch(Context* context,Hook hook,uint32_t pc,bool exhausted) {
    if (!accessViolation) return 0;
    if (exhausted) {
      delivery="Повторный сбой после обработки";
      return 0;
    }
    if (!hook) {
      delivery="Обработчик ядра недоступен";
      return 0;
    }
    uint32_t next=hook(context,pc,store,address);
    if (!next || (next&3)) {
      delivery=next ? "Неверный адрес продолжения" : "Игра не обработала исключение";
      return 0;
    }
    *this={};
    return next;
  }

  template<class Context>
  const char* describe(char (&out)[384], const Context& c, uint32_t instruction,
                       const char* fallback) const {
    if (!detail) return fallback;
    char operands[96]{};
    if ((instruction>>26)==31 && ((instruction>>1)&1023)==151) {
      unsigned a=(instruction>>16)&31, b=(instruction>>11)&31;
      if (a) {
        std::snprintf(operands,sizeof(operands),"\nr%u %08X + r%u %08X",
                      a,uint32_t(c.r[a]),b,uint32_t(c.r[b]));
      } else {
        std::snprintf(operands,sizeof(operands),"\nr%u %08X",b,uint32_t(c.r[b]));
      }
    }
    std::snprintf(out,sizeof(out),"%s %u Б • %08X\n%s%s\nLR %08X%s%s",
                  store?"Запись":"Чтение",width,address,detail,operands,uint32_t(c.lr),
                  delivery?"\n":"",delivery?delivery:"");
    return out;
  }
};

// Only data operations go through this adapter. Fetch and kernel trampolines
// continue to use their own checks. Memory supplies the Xenia heap API.
template<class Memory>
struct GuestMemory {
  Memory* memory;
  DataFault fault{};
  using Page=decltype(memory->QueryRangeAccess(0,0));
  using BaseHeap=std::remove_pointer_t<decltype(memory->LookupHeap(0))>;
  using Kind=decltype(memory->LookupHeap(0)->heap_type());

  static bool allows(Page p, bool store) {
    return p==Page::kReadWrite || (!store && p==Page::kReadOnly);
  }

  bool reject(uint32_t addr,unsigned n,bool store,const char* why,bool violation=false) {
    fault={addr,n,store,why,violation};
    return false;
  }

  // The physical windows share RAM, but only the window through which the
  // guest allocated a page necessarily has a local allocation record. A
  // reserve, guard or read-only record in the requested window is binding.
  // Resolve through an owning virtual view so GPU watches are still active.
  uint8_t* resolve(uint32_t addr,unsigned n,bool store,Page page,const char*& why) {
    if (allows(page,store)) return memory->TranslateVirtual(addr);
    if (page==Page::kReadOnly) {
      why="Страница только для чтения";
      return nullptr;
    }
    auto* heap=memory->LookupHeap(addr);
    if (!heap) {
      why="Адрес вне памяти Xbox 360";
      return nullptr;
    }
    // PhysicalHeap::IsRangeUnallocated also queries the parent. We need
    // to distinguish a missing local record from a missing physical page.
    if (!heap->BaseHeap::IsRangeUnallocated(addr,n)) {
      why=heap->IsPageCommitted(addr) ? "Доступ к странице запрещён" : "Страница зарезервирована";
      return nullptr;
    }
    if (heap->heap_type()!=Kind::kGuestPhysical) {
      why="Память не выделена";
      return nullptr;
    }
    uint32_t physical=memory->GetPhysicalAddress(addr);
    auto* parent=memory->GetPhysicalHeap();
    if (!parent || physical>=parent->heap_size() || n>parent->heap_size()-physical) {
      why="Вне физической памяти Xbox 360";
      return nullptr;
    }
    // Heap::QueryRangeAccess expects an inclusive end. Memory::QueryRangeAccess
    // on a virtual address takes a byte count instead.
    Page backing=parent->QueryRangeAccess(physical,physical+n-1);
    if (!allows(backing,store)) {
      why=backing==Page::kReadOnly ? "Физическая страница только для чтения" :
                                     "Физическая страница недоступна";
      return nullptr;
    }
    constexpr uint32_t windows[]={0xa0000000,0xc0000000,0xe0000000,0x7f000000};
    for (uint32_t base:windows) {
      auto* candidate=memory->LookupHeap(base);
      if (!candidate || candidate==heap || candidate->heap_type()!=Kind::kGuestPhysical ||
          candidate->heap_base()!=base) continue;
      // The 4 KiB window starts at physical 0x1000, not zero.
      uint32_t origin=memory->GetPhysicalAddress(base);
      if (physical<origin) continue;
      uint32_t offset=physical-origin;
      if (offset>=candidate->heap_size() || n>candidate->heap_size()-offset) continue;
      uint32_t owner=base+offset;
      if (allows(memory->QueryRangeAccess(owner,n),store))
        return memory->TranslateVirtual(owner);
    }
    why="Нет доступного отображения памяти";
    return nullptr;
  }

  struct Span {
    uint8_t* first=nullptr;
    uint8_t* second=nullptr;
    unsigned count=0;
  };

  // Check both sides before modifying either. The two 4 KiB pages may be
  // owned by different views and need not be adjacent on the host.
  bool translate(uint32_t addr,unsigned n,bool store,Span& span,Page page) {
    span.count=n;
    if (allows(page,store)) {
      span.first=memory->TranslateVirtual(addr);
      return true;
    }
    const char* why=nullptr;
    unsigned left=4096-(addr&4095);
    if (left<n) {
      if (memory->LookupHeap(addr)!=memory->LookupHeap(addr+n-1))
        return reject(addr,n,store,"Граница областей памяти",true);
      span.count=left;
      page=memory->QueryRangeAccess(addr,left);
    }
    span.first=resolve(addr,span.count,store,page,why);
    if (!span.first) return reject(addr,n,store,why,true);
    if (left<n) {
      span.second=resolve(addr+left,n-left,store,memory->QueryRangeAccess(addr+left,n-left),why);
      if (!span.second) return reject(addr,n,store,why,true);
    }
    return true;
  }

  template<bool store>
  bool transfer(uint32_t addr,unsigned n,uint64_t& value) {
    if (!n || n>8 || n-1>UINT32_MAX-addr)
      return reject(addr,n,store,"Выход за границу адресного пространства");
    auto page=memory->QueryRangeAccess(addr,n);
    if (!allows(page,store)) {
      // Device registers take a guest word in host order, never a RAM pointer.
      if (auto* io=memory->LookupVirtualMappedRange(addr)) {
        if (n!=4 || (addr&3) || ((addr+3)&io->mask)!=io->address)
          return reject(addr,n,store,"Неверный доступ к регистру устройства");
        if constexpr (store) {
          if (!io->write) return reject(addr,n,true,"Устройство не принимает запись");
          io->write(nullptr,io->callback_context,addr,uint32_t(value));
        } else {
          if (!io->read) return reject(addr,n,false,"Устройство не поддерживает чтение");
          value=io->read(nullptr,io->callback_context,addr);
        }
        return true;
      }
    }
    Span span;
    if (!translate(addr,n,store,span,page)) return false;
    uint64_t packed=0;
    auto* bytes=reinterpret_cast<uint8_t*>(&packed);
    if constexpr (store) {
      packed=__builtin_bswap64(value<<(64-8*n));
      std::memcpy(span.first,bytes,span.count);
      if (span.second) std::memcpy(span.second,bytes+span.count,n-span.count);
    } else {
      std::memcpy(bytes,span.first,span.count);
      if (span.second) std::memcpy(bytes+span.count,span.second,n-span.count);
      value=__builtin_bswap64(packed)>>(64-8*n);
    }
    return true;
  }

  bool read(uint32_t addr,unsigned n,uint64_t& value) {
    return transfer<false>(addr,n,value);
  }
  bool write(uint32_t addr,unsigned n,uint64_t value) {
    return transfer<true>(addr,n,value);
  }
  bool exchange(uint32_t addr,unsigned n,uint64_t old,uint64_t value,bool& ok) {
    ok=false;
    if ((n!=4 && n!=8) || (addr&(n-1)))
      return reject(addr,n,true,"Невыровненная атомарная запись");
    Span span;
    if (!translate(addr,n,true,span,memory->QueryRangeAccess(addr,n))) return false;
    if (n==4) {
      uint32_t expected=__builtin_bswap32(uint32_t(old));
      ok=__atomic_compare_exchange_n(reinterpret_cast<uint32_t*>(span.first),&expected,
            __builtin_bswap32(uint32_t(value)),false,__ATOMIC_SEQ_CST,__ATOMIC_RELAXED);
    } else {
      uint64_t expected=__builtin_bswap64(old);
      ok=__atomic_compare_exchange_n(reinterpret_cast<uint64_t*>(span.first),&expected,
            __builtin_bswap64(value),false,__ATOMIC_SEQ_CST,__ATOMIC_RELAXED);
    }
    return true;
  }
};
}  // namespace forge
