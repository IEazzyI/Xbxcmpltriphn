// RePower supports re-entry at each PPC boundary, including indirect calls.
// No graph-dependent register caching or stack forwarding in this mode.
#pragma once
#include <algorithm>
#include <array>
#include <bit>
#include <cmath>
#include <cstring>
#include <format>
#include <optional>
#include <string>
#include <string_view>
#include <rex/types.h>
#include <dis-asm.h>
#include <ppc.h>

namespace rex::codegen {
enum class CSRState : u8 { kUnknown, kFPU, kVMX };
enum class VectorMath : u8 { kPrecise, kFast };
struct Options {
  bool skip_lr=false, skip_msr=false;
  struct {
    VectorMath vmaddfp{},vnmsubfp{},vrefp{},vrsqrtefp{},vexptefp{},vmsum3fp128{},vmsum4fp128{},fres{},frsqrte{};
  } vector_math;
};
struct BuilderContext {
  std::string& out;
  const ppc_insn& insn;
  u32 base;
  CSRState csr_state = CSRState::kUnknown;
  const ppc_insn* next=nullptr;
  u32 consumed=1;
  const Options& GetConfig() const { static const Options opts; return opts; }
  std::string R(size_t i) { return std::format("ctx.r{}",i); }
  std::string F(size_t i) { return std::format("ctx.f{}",i); }
  std::string V(size_t i) { return std::format("ctx.v{}",i); }
  std::string CR(size_t i) { return std::format("ctx.cr{}",i); }
  const char* CTR() { return "ctx.ctr"; }
  const char* XER() { return "ctx.xer"; }
  const char* Reserved() { return "ctx.reserved"; }
  const char* Temp() { return "temp"; }
  const char* VTemp() { return "vTemp"; }
  const char* Env() { return "env"; }
  const char* EA() { return "ea"; }
  template<typename... A> void Print(std::format_string<A...> fmt,A&&... a) {
    std::vformat_to(std::back_inserter(out),fmt.get(),std::make_format_args(a...));
  }
  template<typename... A> void Println(std::format_string<A...> fmt,A&&... a) {
    std::vformat_to(std::back_inserter(out),fmt.get(),std::make_format_args(a...)); out+='\n';
  }
  std::string_view MMIOMacro(std::string_view x) const { return x; }
  std::string_view StackMacro(std::string_view x) const { return x; }
  std::optional<std::string> HoldStackWrite(u8){return std::nullopt;}
  std::optional<std::string> FindStackWrite(u8) const {return std::nullopt;}
  void ConsumeNext();
  void EmitSetFlushMode(bool);
  void EmitVecFPBinary(const char*);
  void EmitVecFPUnaryExpr(std::string_view);
  void EmitVecIntBinary(const char*,const char*);
  void EmitVecIntBinarySwapped(const char*,const char*);
  void EmitVecVarShift(const char*,const char*,u32);
  void EmitLoadDForm(const char*,const char*);
  void EmitLoadXForm(const char*,const char*);
  void EmitStoreDForm(const char*,const char*);
  void EmitStoreXForm(const char*,const char*);
};
const char* GetCRBitName(u32);
u8 AccessWidth(std::string_view);
bool IsRecordForm(const ppc_insn&);
void EmitRecordFormCompare(BuilderContext&);
bool DispatchInstruction(int id,BuilderContext&);
} // namespace rex::codegen
