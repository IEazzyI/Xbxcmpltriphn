  // Lifetime is exactly one Processor. A reset can never cancel the next title.
  forge::Reservations reservations;
  std::atomic<const forge::aot::View*> compiled{nullptr};
  void SelectTitle(uint32_t title,uint32_t media,uint32_t base,uint32_t entry);
  std::atomic<bool> stopping{false};
  void RequestStop() { stopping.store(true,std::memory_order_release); }
  bool Stopping() const { return stopping.load(std::memory_order_acquire); }
  void* AllocThreadData() override { return new forge::Reservations::Token{}; }
  void FreeThreadData(void* data) override {
    delete static_cast<forge::Reservations::Token*>(data);
  }
  uint32_t ReservedLoad32(ppc::PPCContext*,uint32_t) override;
  uint64_t ReservedLoad64(ppc::PPCContext*,uint32_t) override;
  bool ReservedStore32(ppc::PPCContext*,uint32_t,uint32_t) override;
  bool ReservedStore64(ppc::PPCContext*,uint32_t,uint64_t) override;

  // Xenia points the guest's kernel object descriptors at these addresses.
  // Store signed host handlers in a private table. A guest can select a slot,
  // never supply the native target or its opaque arguments.
  struct Callback {
    GuestTrampolineProc proc;
    void* first;
    void* second;
  };
  std::map<uint32_t,Callback> callbacks_;
  std::mutex callbacks_mutex_;
  uint32_t CreateGuestTrampoline(GuestTrampolineProc proc, void* arg1,
                                 void* arg2, bool long_term) override {
    if (!proc) return 0;
    std::lock_guard<std::mutex> lock(callbacks_mutex_);
    for (uint32_t i=0;i<32768;i++) {
      uint32_t pc=0x80000000u+(long_term?32767-i:i)*8;
      if (callbacks_.emplace(pc,Callback{proc,arg1,arg2}).second) return pc;
    }
    return 0;
  }
  void FreeGuestTrampoline(uint32_t pc) override {
    std::lock_guard<std::mutex> lock(callbacks_mutex_);
    callbacks_.erase(pc);
  }
  bool InvokeCallback(uint32_t pc, ppc::PPCContext* ctx) {
    Callback item{};
    {
      std::lock_guard<std::mutex> lock(callbacks_mutex_);
      auto iter=callbacks_.find(pc);
      if (iter==callbacks_.end()) return false;
      item=iter->second;
    }
    // Xenia's single-argument overloads store the converted function pointer
    // with null user data. Restore the original signature before calling it.
    if (!item.first && !item.second)
      reinterpret_cast<SimpleGuestTrampolineProc>(reinterpret_cast<void*>(item.proc))(ctx);
    else
      item.proc(ctx, item.first, item.second);
    return true;
  }
