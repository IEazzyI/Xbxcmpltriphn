#include "xenia/base/clock.h"
#include "xenia/cpu/backend/PowerPC.hpp"
#include "xenia/cpu/mmio_handler.h"
#include "xenia/cpu/ppc/ppc_context.h"
#include "xenia/cpu/processor.h"
#include "xenia/cpu/thread_state.h"
#include "xenia/memory.h"

// The intermediate, standalone X360iOS executable has no host adapter.
extern "C" __attribute__((weak)) void ForgeCPUError(unsigned, unsigned, const char*) {}

namespace xe::cpu::backend {
namespace {
struct GuestBus {
  ThreadState* thread;
  Memory* memory;
  uint8_t* page = nullptr;
  uint32_t tag = 0;

  bool access(uint32_t addr, unsigned length, bool write) {
    auto p = memory->QueryRangeAccess(addr, length);
    return p == xe::memory::PageAccess::kReadWrite ||
           (!write && p == xe::memory::PageAccess::kReadOnly);
  }
  bool fetch(uint32_t addr, uint32_t& word) {
    if (!page || (addr & ~4095u) != tag) {
      tag = addr & ~4095u;
      if (!access(tag, 4096, false)) return false;
      page = memory->TranslateVirtual(tag);
    }
    std::memcpy(&word, page+(addr&4095u), 4);
    word = __builtin_bswap32(word);
    return true;
  }
  bool read(uint32_t addr, unsigned length, uint64_t& value) {
    if (!access(addr, length, false)) {
      auto mmio = MMIOHandler::global_handler();
      uint32_t v;
      if (length != 4 || !mmio || !mmio->CheckLoad(addr, &v)) return false;
      value = v;
      return true;
    }
    value = 0;
    std::memcpy(&value, memory->TranslateVirtual(addr), length);
    value = __builtin_bswap64(value) >> (64-length*8);
    return true;
  }
  bool write(uint32_t addr, unsigned length, uint64_t value) {
    if (!access(addr, length, true)) {
      auto mmio = MMIOHandler::global_handler();
      return length == 4 && mmio && mmio->CheckStore(addr, uint32_t(value));
    }
    value = __builtin_bswap64(value << (64-length*8));
    std::memcpy(memory->TranslateVirtual(addr), &value, length);
    return true;
  }
  bool exchange(uint32_t addr, unsigned length, uint64_t old, uint64_t v, bool& ok) {
    if (!access(addr, length, true) || (addr & (length-1))) return false;
    if (length == 4) {
      uint32_t expected = __builtin_bswap32(uint32_t(old));
      ok = __atomic_compare_exchange_n(memory->TranslateVirtual<uint32_t*>(addr),
          &expected, __builtin_bswap32(uint32_t(v)), false, __ATOMIC_SEQ_CST, __ATOMIC_RELAXED);
    } else {
      uint64_t expected = __builtin_bswap64(old);
      ok = __atomic_compare_exchange_n(memory->TranslateVirtual<uint64_t*>(addr),
          &expected, __builtin_bswap64(v), false, __ATOMIC_SEQ_CST, __ATOMIC_RELAXED);
    }
    return true;
  }
  bool system(uint32_t pc) {
    Function* target = thread->processor()->LookupFunction(pc);
    if (!target || target->behavior() != Function::Behavior::kExtern) return false;
    auto handler = static_cast<GuestFunction*>(target)->extern_handler();
    if (!handler) return false;
    page = nullptr;
    auto ctx = thread->context();
    handler(ctx, ctx->kernel_state);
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
    GuestBus bus{thread, thread->memory()};
    forge::PowerPC<ppc::PPCContext, GuestBus> cpu{*thread->context(), bus};
    if (cpu.run(address(), return_address)) return true;
    ForgeCPUError(cpu.pc, cpu.word, cpu.error);
    return false;
  }
};
}  // namespace
}  // namespace xe::cpu::backend
