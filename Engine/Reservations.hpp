#pragma once
#include <array>
#include <atomic>
#include <cstdint>

namespace forge {
// One table per emulated machine. Never keep reservations in host TLS: a
// guest fiber can move between host threads. Collisions may force a retry.
struct Reservations {
  struct Token {
    uint64_t generation=0, value=0;
    uint32_t address=0;
    unsigned width=0;
  };
  using Counter=std::atomic<uint64_t>;
  std::array<Counter,32768> versions{};

  Counter& line(uint32_t address) {
    uint32_t index=address>>7;
    return versions[(index^(index>>15)) & (versions.size()-1)];
  }
  // Odd numbers cover the interval from a successful conditional claim
  // until publication. Loads seeing an odd generation cannot commit.
  static bool claim(Counter& counter,uint64_t snapshot) {
    return !(snapshot&1) && counter.compare_exchange_strong(
        snapshot,snapshot+1,std::memory_order_acq_rel,std::memory_order_relaxed);
  }
  static void publish(Counter& counter) {
    counter.fetch_add(1,std::memory_order_release);
  }
  void written(uint32_t address) {
    line(address).fetch_add(2,std::memory_order_release);
  }
};
} // namespace forge
