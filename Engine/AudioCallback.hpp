#pragma once
#include <atomic>

namespace forge {
// This scope is entered only on AudioSystem's dedicated host thread, never
// on a guest fiber. StopWorker owns the flag and joins the worker before
// destroying it. Other host waits, including that join, must not be cut short.
class AudioCallback {
  inline static thread_local const std::atomic<bool>* active_=nullptr;
  const std::atomic<bool>* previous_;
 public:
  explicit AudioCallback(const std::atomic<bool>& running):previous_(active_) {
    active_=&running;
  }
  AudioCallback(const AudioCallback&)=delete;
  AudioCallback& operator=(const AudioCallback&)=delete;
  ~AudioCallback() { active_=previous_; }
  static bool current() { return active_!=nullptr; }
  static bool cancelled() {
    return active_ && !active_->load(std::memory_order_acquire);
  }
};
} // namespace forge
