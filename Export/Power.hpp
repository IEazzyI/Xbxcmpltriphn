// RePower CPU module interface. Compile with the ReXGlue revision in build.sh.
#pragma once
#include <algorithm>
#include <bit>
#include <cstring>
#include <iterator>
#include <span>
#include <rex/ppc/context.h>
#include <rex/ppc/fpu.h>
#include <rex/ppc/vmx.h>
namespace rp {
struct Missing {u32 pc,word;};
struct MemoryFault {u32 address;size_t width;};
struct Limit {u32 pc;};
struct Host {
  std::span<u8> ram;
  u32 start=0;
  void (*system)(PPCContext&,u32,Host&)=nullptr;
  u64 (*clock)()=nullptr;
  void (*lock)(bool)=nullptr;
  void invoke(PPCContext& ctx,u32 pc){
    if(!system)throw Missing{pc,0};
    system(ctx,pc,*this);
  }
  u8* checked(u32 address,size_t count){
    auto off=size_t(address-start);
    if(address<start||off>ram.size()||count>ram.size()-off||address>0x100000000ull-count)
      throw MemoryFault{address,count};
    return ram.data()+off;
  }
  template<class T> T load(u32 a){
    T x;std::memcpy(&x,checked(a,sizeof(T)),sizeof(T));
    if constexpr(std::endian::native==std::endian::little)return std::byteswap(x);
    return x;
  }
  template<class T> void store(u32 a,T x){
    if constexpr(std::endian::native==std::endian::little)x=std::byteswap(x);
    std::memcpy(checked(a,sizeof(T)),&x,sizeof(T));
  }
};
struct Block {u32 first,limit;u32(*call)(PPCContext&,Host&,u32);};
u32 entry();
void run(PPCContext&,Host&,u32 pc,u32 stop,u64 maxBlocks);
} // namespace rp
#define REX_LOAD_U8(a) host.load<u8>(u32(a))
#define REX_LOAD_U16(a) host.load<u16>(u32(a))
#define REX_LOAD_U32(a) host.load<u32>(u32(a))
#define REX_LOAD_U64(a) host.load<u64>(u32(a))
#define REX_STORE_U8(a,v) host.store<u8>(u32(a),u8(v))
#define REX_STORE_U16(a,v) host.store<u16>(u32(a),u16(v))
#define REX_STORE_U32(a,v) host.store<u32>(u32(a),u32(v))
#define REX_STORE_U64(a,v) host.store<u64>(u32(a),u64(v))
#define REX_RAW_ADDR(a) host.checked(u32(a),128)
#define REX_QUERY_TIMEBASE() (host.clock?host.clock():throw Missing{pc,0})
#define REX_CHECK_GLOBAL_LOCK() (ctx.msr)
#define REX_ENTER_GLOBAL_LOCK() (host.lock?host.lock(true):throw Missing{pc,0})
#define REX_LEAVE_GLOBAL_LOCK() (host.lock?host.lock(false):throw Missing{pc,0})
#define ppc_trap(c,b,t) throw Missing{pc,u32(t)}
