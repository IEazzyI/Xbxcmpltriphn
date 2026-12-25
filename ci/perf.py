"""Scheduling fixes for the iPhone's two fast and four slow cores."""
from pathlib import Path
import sys

path = Path(sys.argv[1]) / "src/base/threading_posix.cpp"
text = path.read_text()


def replace(old, new):
    global text
    if text.count(old) != 1:
        sys.exit(f"perf.py: expected one '{old}', found {text.count(old)}")
    text = text.replace(old, new)


replace("#include <pthread.h>\n",
        "#include <pthread.h>\n#if defined(__APPLE__)\n#include <mach/mach_time.h>\n"
        "#include <pthread/qos.h>\n#endif\n")

# nanosleep lets iOS delay the wake-up to save power; the game waits this way for the GPU.
replace("void SleepFor(std::chrono::microseconds duration) {\n",
        """void SleepFor(std::chrono::microseconds duration) {
#if defined(__APPLE__)
  if (duration.count() > 0) {
    static const mach_timebase_info_data_t timebase = [] {
      mach_timebase_info_data_t info{};
      mach_timebase_info(&info);
      return info;
    }();
    const u64 ns = static_cast<u64>(duration.count()) * 1000;
    mach_wait_until(mach_absolute_time() + ns * timebase.denom / timebase.numer);
    return;
  }
#endif
""")

# Without this the game's threads may be left on the slow cores.
replace('  SetCurrentThreadName("");\n  detail::RegisterCurrentThread();\n',
        """#if defined(__APPLE__)
  pthread_set_qos_class_self_np(QOS_CLASS_USER_INTERACTIVE, 0);
#endif
  SetCurrentThreadName("");
  detail::RegisterCurrentThread();
""")
path.write_text(text)

# With guest vsync off a late frame no longer waits for the next 16 ms tick. The game then has
# nothing to hold it to 30 fps, so the swap does it instead.
path = Path(sys.argv[1]) / "src/gpu/xenos/vulkan/command_processor.cpp"
text = path.read_text()
replace("""  REX_PROFILE_SCOPE("gpu");
  vertex_buffers_in_sync_[0] = 0;
  vertex_buffers_in_sync_[1] = 0;

  const u32 txnew""", """  REX_PROFILE_SCOPE("gpu");
  vertex_buffers_in_sync_[0] = 0;
  vertex_buffers_in_sync_[1] = 0;

  {
    static std::chrono::steady_clock::time_point next_swap;
    // The launcher's frame limit in microseconds; 0 for none. 32258 is 31 fps.
    static const int frame_us = [] {
      const char* chosen = std::getenv("FC3_FRAME_US");
      return chosen ? std::atoi(chosen) : 32258;
    }();
    std::this_thread::sleep_until(next_swap);
    next_swap = std::max(next_swap, std::chrono::steady_clock::now() - std::chrono::milliseconds(4)) +
                std::chrono::microseconds(frame_us);
  }

  const u32 txnew""")
replace("#include <rex/assert.h>\n", "#include <cstdlib>\n#include <thread>\n\n#include <rex/assert.h>\n")
path.write_text(text)
