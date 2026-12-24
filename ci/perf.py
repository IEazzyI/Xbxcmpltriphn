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
