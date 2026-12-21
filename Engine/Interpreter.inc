#include "xenia/base/clock.h"
#include "xenia/base/logging.h"
#include "xenia/base/mutex.h"
#include "xenia/cpu/backend/AudioCallback.hpp"
#include "xenia/cpu/backend/PowerPC.hpp"
#include "xenia/cpu/backend/GuestTrace.hpp"
#include "xenia/cpu/export_resolver.h"
#include "xenia/cpu/mmio_handler.h"
#include "xenia/cpu/ppc/ppc_context.h"
#include "xenia/cpu/processor.h"
#include "xenia/cpu/thread_state.h"
#include "xenia/memory.h"
#include "xenia/cpu/backend/GuestMemory.hpp"
#include <optional>

// Report only the first occurrence of each milestone in a session.
// The Objective-C host registers a function from our own signed framework.
using ForgeReporter = void (*)(unsigned,unsigned,unsigned,const char*);
static std::atomic<ForgeReporter> forge_reporter{nullptr};
static std::atomic<unsigned> forge_events{0};
extern "C" void ForgeBeginCPU(ForgeReporter reporter) {
  forge_reporter.store(reporter);
  forge_events.store(0);
}
static void ForgeEvent(unsigned kind, unsigned pc, unsigned word, const char* text) {
  if (forge_events.load(std::memory_order_relaxed)&kind) return;
  if ((forge_events.fetch_or(kind)&kind)==0) {
    if (auto report=forge_reporter.load()) report(kind,pc,word,text);
  }
}

// Registered once from the installed application bundle before the first
// processor exists. The host keeps this signed framework loaded for life.
static forge::aot::View forge_image;
extern "C" bool ForgeRegisterImage(const void* data,size_t length) {
  return !forge_image.words && forge_image.open(data,length);
}
namespace xe::cpu::backend {
void NullBackend::SelectTitle(uint32_t title,uint32_t media,uint32_t base,uint32_t entry) {
  bool match=forge_image.matches(title,media,base,entry);
  compiled.store(match?&forge_image:nullptr,std::memory_order_release);
  if (forge_image.words) {
    XELOGI("XboxForge AOT {:08X}/{:08X} match={} blocks={}",title,media,match,forge_image.h.blocks);
    ForgeEvent(16,entry,title,match?"Профиль ARM64 совпал":"Другой диск • интерпретатор PowerPC");
  }
}
namespace {
// Kernel helpers doing interlocked updates participate in the same
// reservations as guest lwarx/ldarx. Their token follows the guest thread.
template<class T>
T KernelLoad(NullBackend& backend,ppc::PPCContext* ctx,uint32_t address) {
  auto* thread=ctx->thread_state;
  forge::GuestMemory<xe::Memory> bus{thread->memory()};
  bus.shared=&backend.reservations;
  uint64_t value=0;
  bool loaded=bus.reserve(address,sizeof(T),value);
  *static_cast<forge::Reservations::Token*>(thread->backend_data())=bus.token;
  if (!loaded) XELOGE("PowerPC kernel reserve failed at {:08X}",address);
  return T(value);
}
template<class T>
bool KernelStore(NullBackend& backend,ppc::PPCContext* ctx,uint32_t address,T value) {
  auto* thread=ctx->thread_state;
  auto& held=*static_cast<forge::Reservations::Token*>(thread->backend_data());
  forge::GuestMemory<xe::Memory> bus{thread->memory()};
  bus.shared=&backend.reservations;
  bus.token=held;
  held={};
  bool ok=false;
  return bus.exchange(address,sizeof(T),bus.token.value,value,ok) && ok;
}
} // namespace

uint32_t NullBackend::ReservedLoad32(ppc::PPCContext* c,uint32_t a) {
  return KernelLoad<uint32_t>(*this,c,a);
}
uint64_t NullBackend::ReservedLoad64(ppc::PPCContext* c,uint32_t a) {
  return KernelLoad<uint64_t>(*this,c,a);
}
bool NullBackend::ReservedStore32(ppc::PPCContext* c,uint32_t a,uint32_t v) {
  return KernelStore(*this,c,a,v);
}
bool NullBackend::ReservedStore64(ppc::PPCContext* c,uint32_t a,uint64_t v) {
  return KernelStore(*this,c,a,v);
}

namespace {
struct GuestBus : forge::GuestMemory<xe::Memory> {
  ThreadState* thread;
  NullBackend* backend;
  uint8_t* page = nullptr;
  uint32_t tag = 0;
  unsigned spins=0;
  const forge::aot::View* native=nullptr;
  std::optional<xe::global_unique_lock_type> interruptLock;
  forge::GuestTrace trace{};
  explicit GuestBus(ThreadState* state)
      : forge::GuestMemory<xe::Memory>{state->memory()}, thread(state),
        backend(static_cast<NullBackend*>(state->processor()->backend())) {
    shared=&backend->reservations;
    native=backend->compiled.load(std::memory_order_acquire);
  }
  void interrupts(bool enabled) {
    if (enabled) interruptLock.reset();
    else if (!interruptLock) interruptLock.emplace(xe::global_critical_region::AcquireDirect());
  }
  template<class CPU>
  uint32_t compiled(CPU& cpu,uint32_t stop,uint32_t& next,unsigned& retired) {
    if (!native) return forge::aot::Slow;
    auto start=cpu.pc,op=cpu.word;
    auto kind=native->run(cpu,stop,next,retired);
    if (kind==forge::aot::Native && !(forge_events.load(std::memory_order_relaxed)&32))
      ForgeEvent(32,start,op,"Выполнен первый блок ARM64 без JIT");
    return kind;
  }
  bool stopping() const { return backend->Stopping() || forge::AudioCallback::cancelled(); }

  bool fetch(uint32_t addr, uint32_t& word) {
    if (addr-0x80000000u < 0x40000u) {
      word=(addr&4) ? 0x4e800020u : 0x44000042u;
      return true;
    }
    if (!page || (addr & ~4095u) != tag) {
      page = nullptr;
      tag = addr & ~4095u;
      if (!allows(memory->QueryRangeAccess(tag,4096),false)) return false;
      page = memory->TranslateVirtual(tag);
    }
    std::memcpy(&word, page+(addr&4095u), 4);
    word = __builtin_bswap32(word);
    return true;
  }
  void executed(uint32_t pc, uint32_t word) {
    ForgeEvent(1,pc,word,"выполнена первая инструкция");
  }
  uint32_t resumeDataFault(uint32_t pc,uint32_t word,bool exhausted) {
    if (!fault.accessViolation || stopping()) return 0;
    // Guest exception filters can call back into the interpreter, change
    // mappings and replace the register state. Never reuse the old page.
    page=nullptr;
    trace.source=UINT32_MAX;
    auto hook=thread->processor()->data_fault_hook();
    auto next=fault.dispatch(thread->context(),hook,pc,exhausted);
    if (next) {
      char message[128];
      std::snprintf(message,sizeof(message),"обработчик игры вернул адрес %08X",next);
      ForgeEvent(8,pc,word,message);
    }
    return next;
  }
  bool system(uint32_t pc) {
    if (stopping()) return false;
    if (pc-0x80000000u < 0x40000u) {
      page=nullptr;
      return backend->InvokeCallback(pc,thread->context());
    }
    Function* target = thread->processor()->LookupFunction(pc);
    if (!target || target->behavior() != Function::Behavior::kExtern) return false;
    auto* function=static_cast<GuestFunction*>(target);
    auto handler = function->extern_handler();
    if (!handler) return false;
    page = nullptr;
    auto ctx = thread->context();
    auto entry=function->export_data();
    auto lr=uint32_t(ctx->lr), input=uint32_t(ctx->r[3]);
    // Standard kernel trampolines take only PPCContext. SetupExtern also
    // supports custom two-argument handlers with no registered export.
    if (entry && entry->get_type()==Export::Type::kFunction && entry->function_data.trampoline) {
      entry->function_data.trampoline(ctx);
      trace.returned(pc,lr,input,uint32_t(ctx->r[3]),entry->name);
    } else {
      handler(ctx, ctx->kernel_state);
      trace.returned(pc,lr,input,uint32_t(ctx->r[3]),nullptr);
    }
    if (stopping()) return false;
    ForgeEvent(2,pc,0x44000042,"возврат из системного вызова Xbox 360");
    return true;
  }
  uint64_t ticks() { return Clock::QueryGuestTickCount(); }
  void spin(uint32_t pc) {
    if ((++spins&15) || interruptLock || !spin_wait_release_handler || stopping() ||
        xe::global_critical_region::is_held_by_current_thread()) return;
    page=nullptr;
    auto* ctx=thread->context();
    ctx->last_safepoint_pc=pc;
    spin_wait_release_handler(ctx,1000);
  }
  bool poll(uint32_t pc) {
    if (stopping()) return false;
    auto ctx = thread->context();
    page = nullptr;
    ctx->last_safepoint_pc = pc;
    // The scheduler re-arms this byte when the guest cannot yield yet.
    if (!interruptLock && __atomic_load_n(&ctx->preempt_requested, __ATOMIC_ACQUIRE) && preempt_yield_handler &&
        __atomic_exchange_n(&ctx->preempt_requested,0,__ATOMIC_ACQ_REL))
      preempt_yield_handler(ctx);
    return !stopping();
  }
};
class InterpretedFunction final : public GuestFunction {
 public:
  using GuestFunction::GuestFunction;
  uint8_t* machine_code() const override { return nullptr; }
  size_t machine_code_length() const override { return 0; }

  bool CallImpl(ThreadState* thread, uint32_t return_address) override {
    GuestBus bus(thread);
    forge::PowerPC<ppc::PPCContext, GuestBus> cpu{*thread->context(), bus};
    if (cpu.run(address(), return_address)) return true;
    if (bus.stopping()) return false;
    char summary[384];
    auto& ctx=*thread->context();
    std::string report=bus.fault.describe(summary,ctx,cpu.word,cpu.error);
    report+="\n\n";
    char identity[80];
    std::snprintf(identity,sizeof(identity),"Поток %08X • вход %08X\n",thread->thread_id(),address());
    report+=identity;
    report+=bus.trace.report(ctx,cpu.word);
    XELOGE("XboxForge PowerPC PC {:08X} | {:08X}\n{}",cpu.pc,cpu.word,report);
    ForgeEvent(4,cpu.pc,cpu.word,report.c_str());
    return false;
  }
};
}  // namespace
}  // namespace xe::cpu::backend
