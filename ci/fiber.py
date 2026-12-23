"""Give the SDK a working fiber switch on iPhone.

iOS does not implement getcontext/swapcontext, so every fiber came back null and the game
crashed in Fiber::Destroy. This swaps in a small arm64 context switch.
"""
from pathlib import Path
import sys

sdk = Path(sys.argv[1])


def edit(path, old, new):
    text = path.read_text()
    if text.count(old) != 1:
        sys.exit(f"{path.name}: expected exactly one '{old}', found {text.count(old)}")
    path.write_text(text.replace(old, new))


header = sdk / "include/rex/platform/thread.h"
edit(header, "  ucontext_t context_{};\n", "  [[maybe_unused]] ucontext_t context_{};  // unused on iPhone\n  void* saved_sp_ = nullptr;\n")

source = sdk / "src/base/fiber_posix.cpp"
edit(source, "#include <memory>\n", r'''#include <memory>

#if defined(__APPLE__)
#include <TargetConditionals.h>
#endif
#if defined(__aarch64__) && (TARGET_OS_IOS || defined(REX_FIBER_ASM))
#define REX_FIBER_ARM64 1
#if defined(__APPLE__)
#define REX_HIDDEN ".private_extern "
#else
#define REX_HIDDEN ".hidden "
#endif
// rex_fiber_switch(save_sp, new_sp) keeps the registers a call must preserve.
// rex_fiber_start calls x19 and marks the bottom of the stack for the unwinder.
asm(".text\n"
    ".p2align 2\n"
    ".globl rex_fiber_switch\n" REX_HIDDEN "rex_fiber_switch\n"
    "rex_fiber_switch:\n"
    "  sub sp, sp, #160\n"
    "  stp x19, x20, [sp, #0]\n"
    "  stp x21, x22, [sp, #16]\n"
    "  stp x23, x24, [sp, #32]\n"
    "  stp x25, x26, [sp, #48]\n"
    "  stp x27, x28, [sp, #64]\n"
    "  stp x29, x30, [sp, #80]\n"
    "  stp d8, d9, [sp, #96]\n"
    "  stp d10, d11, [sp, #112]\n"
    "  stp d12, d13, [sp, #128]\n"
    "  stp d14, d15, [sp, #144]\n"
    "  mov x9, sp\n"
    "  str x9, [x0]\n"
    "  mov sp, x1\n"
    "  ldp x19, x20, [sp, #0]\n"
    "  ldp x21, x22, [sp, #16]\n"
    "  ldp x23, x24, [sp, #32]\n"
    "  ldp x25, x26, [sp, #48]\n"
    "  ldp x27, x28, [sp, #64]\n"
    "  ldp x29, x30, [sp, #80]\n"
    "  ldp d8, d9, [sp, #96]\n"
    "  ldp d10, d11, [sp, #112]\n"
    "  ldp d12, d13, [sp, #128]\n"
    "  ldp d14, d15, [sp, #144]\n"
    "  add sp, sp, #160\n"
    "  ret\n"
    ".p2align 2\n"
    ".globl rex_fiber_start\n" REX_HIDDEN "rex_fiber_start\n"
    "rex_fiber_start:\n"
    "  .cfi_startproc\n"
    "  .cfi_undefined x30\n"
    "  blr x19\n"
    "  brk #1\n"
    "  .cfi_endproc\n");
extern "C" void rex_fiber_switch(void** save_sp, void* new_sp) asm("rex_fiber_switch");
extern "C" void rex_fiber_start() asm("rex_fiber_start");
#endif
''')
edit(source, "  if (getcontext(&f->context_) == -1) {\n    return nullptr;\n  }\n  f->is_thread_fiber_ = true;",
     "#if !REX_FIBER_ARM64\n  if (getcontext(&f->context_) == -1) {\n    return nullptr;\n  }\n#endif\n  f->is_thread_fiber_ = true;")
edit(source, "  f->stack_.resize(stack_size);\n",
     """  f->stack_.resize(stack_size);

#if REX_FIBER_ARM64
  // The first switch "returns" into rex_fiber_start with the entry function in x19.
  const auto top = reinterpret_cast<uintptr_t>(f->stack_.data() + f->stack_.size()) & ~uintptr_t{15};
  auto* frame = reinterpret_cast<uint64_t*>(top) - 20;
  for (int i = 0; i < 20; ++i) frame[i] = 0;
  frame[0] = reinterpret_cast<uint64_t>(&Fiber::Trampoline);  // x19
  frame[11] = reinterpret_cast<uint64_t>(&rex_fiber_start);   // x30
  f->saved_sp_ = frame;
#else
""")
edit(source, "  makecontext(&f->context_, &Fiber::Trampoline, 0);\n",
     "  makecontext(&f->context_, &Fiber::Trampoline, 0);\n#endif\n")
edit(source, "  swapcontext(&from->context_, &target->context_);\n",
     """#if REX_FIBER_ARM64
  rex_fiber_switch(&from->saved_sp_, target->saved_sp_);
#else
  swapcontext(&from->context_, &target->context_);
#endif
""")
