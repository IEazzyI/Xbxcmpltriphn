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
