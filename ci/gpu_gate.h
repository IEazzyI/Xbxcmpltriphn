// iOS kills GPU work sent from the background, and MoltenVK then loses the device.
// Every submission waits here until the app is active again.
#pragma once
#include <TargetConditionals.h>

#if TARGET_OS_IOS
#include <CoreFoundation/CoreFoundation.h>
#include <pthread.h>
#include <unistd.h>
#include <atomic>

namespace fc3 {

class GpuGate {
 public:
  GpuGate() {
    Observe(CFSTR("UIApplicationWillResignActiveNotification"), &Pause);
    Observe(CFSTR("UIApplicationDidBecomeActiveNotification"), &Resume);
  }

  // Call before taking a queue lock, never while holding one.
  static void Wait() {
    while (!active_.load()) {
      if (pthread_main_np()) {
        // The "active again" notification arrives on this thread, so keep its run loop going.
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.05, false);
      } else {
        usleep(20000);
      }
    }
  }

 private:
  static void Observe(CFStringRef name, CFNotificationCallback callback) {
    CFNotificationCenterAddObserver(CFNotificationCenterGetLocalCenter(), &active_, callback, name,
                                    nullptr, CFNotificationSuspensionBehaviorDeliverImmediately);
  }
  static void Pause(CFNotificationCenterRef, void*, CFNotificationName, const void*, CFDictionaryRef) {
    active_.store(false);
  }
  static void Resume(CFNotificationCenterRef, void*, CFNotificationName, const void*, CFDictionaryRef) {
    active_.store(true);
  }
  inline static std::atomic<bool> active_{true};
};

inline GpuGate gpu_gate;  // registers when the library loads

}  // namespace fc3
#define FC3_WAIT_FOR_GPU() ::fc3::GpuGate::Wait()
#else
#define FC3_WAIT_FOR_GPU() ((void)0)
#endif
