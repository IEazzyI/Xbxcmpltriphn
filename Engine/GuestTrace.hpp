#pragma once
#include <array>
#include <cstdint>
#include <cstdio>
#include <string>

namespace forge {
// Each interpreter invocation owns its history, including nested handlers.
// No strings, stack walks or reads from guest memory on the instruction path.
struct GuestTrace {
  using W=uint32_t;
  struct Step { W pc,word,r3,r10,r11,source; };
  struct Load { W pc,address,value; bool seen; };
  struct Call { W pc,target,r3,r4,r5; };
  struct Import { W pc,lr,input,result; char name[48]; };
  template<class T,unsigned N> struct History {
    std::array<T,N> rows{};
    unsigned cursor=0, count=0;
    T& push() {
      auto& row=rows[cursor];
      cursor=(cursor+1)%N;
      if (count<N) ++count;
      return row;
    }
    template<class Emit> void each(Emit emit) const {
      for (unsigned i=0;i<count;++i) emit(rows[(cursor+N-count+i)%N]);
    }
  };
  History<Step,32> steps;
  History<Call,6> calls;
  History<Import,6> imports;
  std::array<Load,32> loads{};
  W source=UINT32_MAX;
  void loaded(W address) { source=address; }
  void loadedGpr(unsigned reg,W pc,W address,W value) {
    loads[reg]={pc,address,value,true};
  }
  template<class Context>
  void executed(W pc,W word,W next,const Context& c) {
    steps.push()={pc,word,W(c.r[3]),W(c.r[10]),W(c.r[11]),source};
    source=UINT32_MAX;
    W op=word>>26,x=(word>>1)&1023;
    if ((word&1) && next!=pc+4 &&
        (op==16 || op==18 || (op==19 && (x==16 || x==528))))
      calls.push()={pc,next,W(c.r[3]),W(c.r[4]),W(c.r[5])};
  }
  void returned(W pc,W lr,W input,W result,const char* name) {
    auto& row=imports.push();
    row={pc,lr,input,result,{}};
    // Only accept static kernel symbol identifiers, never arbitrary paths.
    if (name) for (unsigned i=0;i+1<sizeof(row.name) && name[i];++i) {
      char c=name[i];
      if ((c>='A' && c<='Z') || (c>='a' && c<='z') || (c>='0' && c<='9') || c=='_')
        row.name[i]=c;
      else break;
    }
  }

  template<class Context> std::string report(const Context& c,W instruction=0) const {
    std::string out;
    out.reserve(3200);
    char line[192];
    std::snprintf(line,sizeof(line),"CR %08X CTR %08X XER %08X",
                  W(c.cr()),W(c.ctr),W(c.xer()));
    out+=line;
    for (unsigned r=0;r<32;++r) {
      std::snprintf(line,sizeof(line),"%cr%u %08X",r%4==0 ? '\n':' ',r,W(c.r[r]));
      out+=line;
    }
    // Distinguish a loaded address from a constant or an arithmetic result.
    // This is the last memory load, not necessarily the last writer.
    auto lastLoad=[&](unsigned reg) {
      const auto& load=loads[reg];
      if (!load.seen) return;
      std::snprintf(line,sizeof(line),"\nПоследнее чтение r%u • PC %08X [%08X] = %08X",
                    reg,load.pc,load.address,load.value);
      out+=line;
    };
    unsigned a=instruction>>16&31,b=instruction>>11&31,op=instruction>>26;
    if (a) lastLoad(a);
    if ((op==31 || op==4) && (!a || a!=b)) lastLoad(b);
    if (imports.count) out+="\nЯдро • PC LR r3 до и после";
    imports.each([&](const Import& e){
      std::snprintf(line,sizeof(line),"\n%08X %08X %08X>%08X %s",e.pc,e.lr,e.input,e.result,e.name);
      out+=line;
    });
    if (calls.count) out+="\nВызовы • PC адрес r3 r4 r5";
    calls.each([&](const Call& s){
      std::snprintf(line,sizeof(line),"\n%08X>%08X %08X %08X %08X",s.pc,s.target,s.r3,s.r4,s.r5);
      out+=line;
    });
    if (steps.count) out+="\nВыполнено • PC код r3 r10 r11 [чтение]";
    steps.each([&](const Step& s){
      std::snprintf(line,sizeof(line),"\n%08X %08X %08X %08X %08X",s.pc,s.word,s.r3,s.r10,s.r11);
      out+=line;
      if (s.source!=UINT32_MAX) {
        std::snprintf(line,sizeof(line)," [%08X]",s.source);
        out+=line;
      }
    });
    return out;
  }
};
}  // namespace forge
