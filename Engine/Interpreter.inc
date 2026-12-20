#include "xenia/base/clock.h"
#include "xenia/cpu/backend/PowerPC.hpp"
#include "xenia/cpu/mmio_handler.h"
#include "xenia/cpu/ppc/ppc_context.h"
#include "xenia/cpu/processor.h"
#include "xenia/cpu/thread_state.h"
#include "xenia/memory.h"
#include "xenia/cpu/backend/GuestMemory.hpp"

// Log only the first instruction, kernel return, and fault of each session.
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

namespace xe::cpu::backend {
namespace {
struct GuestBus : forge::GuestMemory<xe::Memory> {
  ThreadState* thread;
  uint8_t* page = nullptr;
  uint32_t tag = 0;

  bool fetch(uint32_t addr, uint32_t& word) {
    if (addr-0x80000000u < 0x40000u) {
      word=(addr&4) ? 0x4e800020u : 0x44000042u;
      return true;
    }
    if (!page || (addr & ~4095u) != tag) {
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
  bool system(uint32_t pc) {
    if (pc-0x80000000u < 0x40000u) {
      page=nullptr;
      auto backend=static_cast<NullBackend*>(thread->processor()->backend());
      return backend->InvokeCallback(pc,thread->context());
    }
    Function* target = thread->processor()->LookupFunction(pc);
    if (!target || target->behavior() != Function::Behavior::kExtern) return false;
    auto handler = static_cast<GuestFunction*>(target)->extern_handler();
    if (!handler) return false;
    page = nullptr;
    auto ctx = thread->context();
    handler(ctx, ctx->kernel_state);
    ForgeEvent(2,pc,0x44000042,"возврат из системного вызова Xbox 360");
    return true;
  }
  uint64_t ticks() { return Clock::QueryGuestTickCount(); }
  bool poll(uint32_t pc) {
    auto ctx = thread->context();
    page = nullptr;
    ctx->last_safepoint_pc = pc;
    if (__atomic_load_n(&ctx->preempt_requested, __ATOMIC_ACQUIRE) && preempt_yield_handler)
      preempt_yield_handler(ctx);
    return true;
  }
};
class InterpretedFunction final : public GuestFunction {
 public:
  using GuestFunction::GuestFunction;
  uint8_t* machine_code() const override { return nullptr; }
  size_t machine_code_length() const override { return 0; }

  bool CallImpl(ThreadState* thread, uint32_t return_address) override {
    GuestBus bus{{thread->memory()},thread};
    forge::PowerPC<ppc::PPCContext, GuestBus> cpu{*thread->context(), bus};
    if (cpu.run(address(), return_address)) return true;
    char report[384];
    ForgeEvent(4,cpu.pc,cpu.word,
               bus.fault.describe(report,*thread->context(),cpu.word,cpu.error));
    return false;
  }
};
}  // namespace
}  // namespace xe::cpu::backend
