#pragma once
#include <atomic>
#include <array>
#include <bit>
#include <cmath>
#include <cstdint>
#include <cstring>
#include <limits>
#include "StaticImage.hpp"

// Direct interpreter for the 64-bit Xbox 360 PowerPC with a 32-bit address
// space. The bus returns big-endian integers in host order. It owns all
// translations and system calls. No guest byte is ever a host code pointer.
namespace forge {
template<class Context, class Bus>
struct PowerPC {
  using U = uint64_t;
  using S = int64_t;
  using W = uint32_t;
  using I = int32_t;
  Context& c;
  Bus& bus;
  W pc = 0, word = 0;
  const char* error = nullptr;
  W reserved = 0;
  unsigned reservation = 0;
  U expected = 0;
  bool fail(const char* reason) { error = reason; return false; }
  static U sx(W n) { return U(S(I(n))); }
  static U mask(unsigned first, unsigned last) {
    U l = ~U(0) >> first, h = ~U(0) << (63-last);
    return first <= last ? l & h : l | h;
  }
  static W byteMask(unsigned x) {
    W out = 0;
    for (unsigned bit=0; bit<8; ++bit)
      if (x & (1u << bit)) out |= 15u << (bit*4);
    return out;
  }
  void field(unsigned n, W bits) {
    W shift = 28-4*n;
    c.set_cr((W(c.cr()) & ~(15u << shift)) | ((bits&15) << shift));
  }
  template<class T> void compare(unsigned n, T a, T b) {
    field(n, (a < b ? 8 : a > b ? 4 : 2) | c.xer_so);
  }
  void record(U v) { compare(0, S(v), S(0)); }
  bool branch(unsigned bo, unsigned bi) {
    if (!(bo & 4)) --c.ctr;
    return ((bo & 4) || (bool(c.ctr) != bool(bo & 2))) &&
           ((bo & 16) || (bool(c.cr() & (0x80000000u >> bi)) == bool(bo & 8)));
  }
  bool trap(unsigned to, U a, U b, bool wide) {
    S x = wide ? S(a) : S(I(a)), y = wide ? S(b) : S(I(b));
    if (((to&16) && x<y) || ((to&8) && x>y) || ((to&4) && x==y) ||
        ((to&2) && U(x)<U(y)) || ((to&1) && U(x)>U(y)))
      return fail("Ловушка PowerPC");
    return true;
  }
  U sum(U a, U b, U carry, bool ca, bool oe) {
    U v = a+b+carry;
    if (ca) c.xer_ca = v < a || (carry && v == a);
    if (oe) {
      c.xer_ov = ((a^v) & (b^v)) >> 63;
      c.xer_so |= c.xer_ov;
    }
    return v;
  }
  bool read(W addr, unsigned size, U& v) {
    if (!bus.read(addr,size,v)) return fail("Ошибка чтения памяти");
    if constexpr (requires { bus.trace.loaded(addr); }) bus.trace.loaded(addr);
    return true;
  }
  bool write(W addr, unsigned size, U v) {
    if (reservation && ((reserved^addr) >> 7)==0) reservation=0;
    return bus.write(addr,size,v) || fail("Ошибка записи памяти");
  }
  void loadRegister(unsigned reg,W addr,U value) {
    c.r[reg]=value;
    if constexpr (requires { bus.trace.loadedGpr(reg,pc,addr,W(value)); })
      bus.trace.loadedGpr(reg,pc,addr,W(value));
  }
  bool memory(unsigned op, W addr, unsigned d, unsigned a) {
    U v = 0;
    if ((op&1) && !a) return fail("Неверный адрес обновления");
    switch (op&~1u) {
      case 32: case 34: case 40: case 42: case 58: case 60:
        if (!read(addr, (op&~1u)==58 ? 8 : (op&~1u)==34 ? 1 : op>=40 && op<=43 ? 2 : 4, v)) return false;
        if (op==42 || op==43) v=U(S(int16_t(v)));
        if (op==60 || op==61) v=sx(v);
        loadRegister(d,addr,v);
        break;
      case 36: case 38: case 44: case 62:
        if (!write(addr, op==62 || op==63 ? 8 : (op&~1u)==38 ? 1 : (op&~1u)==44 ? 2 : 4, c.r[d]))
          return false;
        break;
      case 48: case 50:
        if (!read(addr, op<50 ? 4 : 8, v)) return false;
        c.f[d] = op<50 ? double(std::bit_cast<float>(W(v))) : std::bit_cast<double>(v);
        break;
      case 52: case 54:
        if (!write(addr, op<54 ? 4 : 8,
                   op<54 ? U(std::bit_cast<W>(float(c.f[d]))) : std::bit_cast<U>(c.f[d]))) return false;
        break;
      default: return fail("Неизвестная операция памяти");
    }
    if (op&1) c.r[a]=addr;
    return true;
  }
  bool run(W start, W stop) {
    error=nullptr;
    W budget=0;
    bool first=true;
    bool retrying=false;
    unsigned redirects=0;
    for (pc=start; pc!=stop;) {
      word=0;
      if (!budget) {
        if (!bus.poll(pc)) return fail("Выполнение остановлено");
        budget=1024;
      }
      if ((pc&3) || !bus.fetch(pc,word)) return fail("Адрес команды недоступен");
      W next=pc+4;
      unsigned retired=1;
      W startPC=pc, startWord=word;
      W kind=aot::Slow;
      if constexpr (requires { bus.compiled(*this,stop,next,retired); })
        kind=bus.compiled(*this,stop,next,retired);
      budget=retired>=budget?0:budget-retired;
      if (!dispatch(kind,next)) {
        if constexpr (requires { bus.resumeDataFault(pc,word,retrying); }) {
          // A handler may remap data and request a retry, or install a
          // different PC and register state. Never guess the return address.
          reservation=0;
          W resume=bus.resumeDataFault(pc,word,retrying || redirects>=8);
          if (!resume || (resume&3)) return false;
          retrying=resume==pc;
          ++redirects;
          pc=resume;
          error=nullptr;
          continue;
        }
        return false;
      }
      if constexpr (requires { bus.trace.executed(pc,word,next,c); })
        bus.trace.executed(pc,word,next,c);
      retrying=false;
      redirects=0;
      if constexpr (requires { bus.executed(pc,word); }) {
        if (first) bus.executed(startPC,startWord);
      }
      first=false;
      pc=next;
    }
    return true;
  }
  bool dispatch(W kind,W& next) {
    if (kind==aot::Native) return true;
    if (kind==aot::Slow) return step(next);
    W op=word>>26,d=word>>21&31,a=word>>16&31,b=word>>11&31,x=word>>1&1023;
    switch (kind) {
      case aot::Memory: return memory(op,W((a?c.r[a]:0)+U(S(int16_t(word)))),d,a);
      case aot::Double:
        if ((word&3)>(op==58?2u:1u)) return fail("Неверная команда DS");
        return memory(op+(word&3),W((a?c.r[a]:0)+U(S(int16_t(word&0xfffc)))),d,a);
      case aot::Extended: return extended(d,a,b,x);
      case aot::Float: return floating(d,a,b,x,op==59);
      case aot::Vector: return vector(d,a,b);
      default: return step(next);
    }
  }
  bool step(W& next) {
    W op=word>>26, d=word>>21&31, a=word>>16&31, b=word>>11&31, x=word>>1&1023;
    W imm=word&65535;
    U si=U(S(int16_t(imm))), A=c.r[a], B=c.r[b], base=a ? A : 0, D=c.r[d], v;
    bool rc=word&1;
    switch (op) {
      case 2: case 3: return trap(d,A,si,op==2);
      case 7: c.r[d]=A*si; break;
      case 8: c.r[d]=sum(~A,si,1,true,false); break;
      case 10: compare(d>>2,(d&1)?A:U(W(A)),U(imm)); break;
      case 11: compare(d>>2,(d&1)?S(A):S(I(A)),S(si)); break;
      case 12: case 13:
        c.r[d]=sum(A,si,0,true,false);
        if (op==13) record(c.r[d]);
        break;
      case 14: case 15: c.r[d]=base+(si<<(op==14 ? 0 : 16)); break;
      case 16: case 18: {
        W off=op==16 ? W(I(int16_t(word&0xfffc))) : W(I(word<<6)>>6)&~3u;
        if (op==18 || branch(d,a)) next=((word&2) ? 0u : pc)+off;
        if (rc) c.lr=pc+4;
        break;
      }
      case 17:
        reservation=0;
        return (word==0x44000042 && bus.system(pc)) || fail("Недоступен системный вызов Xbox 360");
      case 19: {
        if (x==16 || x==528) {
          W addr=W(x==16 ? c.lr : c.ctr);
          if (branch(d,a)) next=addr&~3u;
          if (rc) c.lr=pc+4;
          break;
        }
        if (x==0) { field(d>>2,W(c.cr()>>(28-4*(a>>2)))); break; }
        if (x==150) { std::atomic_thread_fence(std::memory_order_seq_cst); break; }
        W cr=W(c.cr()), bit=0x80000000u>>d;
        bool l=cr&(0x80000000u>>a), r=cr&(0x80000000u>>b), t;
        switch (x) {
          case 33: t=!(l||r); break;
          case 129: t=l&&!r; break;
          case 193: t=l!=r; break;
          case 225: t=!(l&&r); break;
          case 257: t=l&&r; break;
          case 289: t=l==r; break;
          case 417: t=l||!r; break;
          case 449: t=l||r; break;
          default: return fail("Неподдерживаемая команда CR");
        }
        c.set_cr(t ? cr|bit : cr&~bit);
        break;
      }
      case 20: case 21: case 23: {
        // The rotated word is duplicated across both halves. A wrapping
        // mask includes the upper half, which can affect CR0 and branches.
        U m=mask(32+(word>>6&31),32+(word>>1&31));
        U rotated=std::rotl(W(D),int(op==23 ? B&31 : b));
        v=((rotated<<32)|rotated)&m;
        if (op==20) v|=A&~m;
        c.r[a]=v;
        if (rc) record(v);
        break;
      }
      case 24: case 25: case 26: case 27: case 28: case 29:
        v=U(imm)<<((op&1)*16);
        c.r[a]=op<26 ? D|v : op<28 ? D^v : D&v;
        if (op>=28) record(c.r[a]);
        break;
      case 30: {
        unsigned type=word>>2&7, sh=b|((word&2)<<4), mb=(word>>6&31)|(word&32);
        U m;
        if (type==0) m=mask(mb,63);
        else if (type==1) m=mask(0,mb);
        else if (type<=3) m=mask(mb,63-sh);
        else if (type==4) { sh=B&63; m=(word&2) ? mask(0,mb) : mask(mb,63); }
        else return fail("Неподдерживаемый сдвиг");
        v=std::rotl(D,int(sh))&m;
        if (type==3) v|=A&~m;
        c.r[a]=v;
        if (rc) record(v);
        break;
      }
      case 31: return extended(d,a,b,x);
      case 46: {
        // The exception handler must see the registers before a failed load.
        U words[32];
        W addr=W(base+si);
        for (unsigned n=d;n<32;++n,addr+=4) if (!read(addr,4,words[n])) return false;
        for (unsigned n=d;n<32;++n) loadRegister(n,W(base+si)+(n-d)*4,words[n]);
        break;
      }
      case 47: {
        W addr=W(base+si);
        for (unsigned n=d;n<32;++n,addr+=4) {
          if (!write(addr,4,c.r[n])) return false;
        }
        break;
      }
      case 58: case 62:
        if ((word&3)>(op==58 ? 2u : 1u)) return fail("Неверная команда DS");
        return memory(op+(word&3),W(base+(si&~U(3))),d,a);
      case 59: case 63: return floating(d,a,b,x,op==59);
      case 4: case 5: case 6: return vector(d,a,b);
      default:
        if (op>=32 && op<56) return memory(op,W(base+si),d,a);
        return fail("Неподдерживаемая команда PowerPC");
    }
    return true;
  }
  bool extended(unsigned d, unsigned a, unsigned b, unsigned x) {
    U D=c.r[d], A=c.r[a], B=c.r[b], v=0;
    W addr=W((a?A:0)+B), spr=a|(b<<5);
    bool rc=word&1, oe=x&512;
    unsigned dest=a;
    switch (x) {
      case 0: case 32:
        if (x) compare(d>>2, (d&1)?A:U(W(A)), (d&1)?B:U(W(B)));
        else compare(d>>2, (d&1)?S(A):S(I(A)), (d&1)?S(B):S(I(B)));
        return true;
      case 4: case 68: return trap(d,A,B,x==68);
      case 19: c.r[d]=W(c.cr()) & ((word&0x100000) ? byteMask(word>>12) : ~0u); return true;
      case 144: {
        W m=byteMask(word>>12);
        c.set_cr((W(c.cr())&~m)|(W(D)&m));
        return true;
      }
      case 512: field(d>>2,c.xer()>>28); c.xer_so=c.xer_ov=c.xer_ca=0; return true;
      case 83: c.r[d]=c.msr; return true;
      case 146: case 178: {
        // ReXGlue builder/system.cpp: the Xenon mtmsrd interrupt
        // sequence writes EE and RI, not the whole source register.
        U value=x==178 ? ((D&0x8002u)|(c.msr&~U(0x8002))) : D;
        if constexpr (requires { bus.interrupts(true); })
          if ((c.msr^value)&0x8000) bus.interrupts((value&0x8000)!=0);
        c.msr=value;
        return true;
      }
      case 339: case 371:
        switch (spr) {
          case 1: c.r[d]=c.xer(); break;
          case 8: c.r[d]=c.lr; break;
          case 9: c.r[d]=c.ctr; break;
          case 256: c.r[d]=c.vrsave; break;
          case 268: c.r[d]=bus.ticks(); break;
          case 269: c.r[d]=bus.ticks()>>32; break;
          case 287: c.r[d]=0x710800; break;
          default: return fail("Неизвестный регистр SPR");
        }
        return true;
      case 467:
        switch (spr) {
          case 1: c.set_xer(W(D)); break;
          case 8: c.lr=D; break;
          case 9: c.ctr=D; break;
          case 256: c.vrsave=W(D); break;
          default: return fail("Неизвестный регистр SPR");
        }
        return true;
      case 20: case 84: {
        reservation=x==20?4:8;
        reserved=addr;
        bool valid=false;
        if constexpr (requires { bus.reserve(addr,reservation,expected); }) {
          valid=bus.reserve(addr,reservation,expected);
          if constexpr (requires { bus.trace.loaded(addr); }) {
            if (valid) bus.trace.loaded(addr);
          }
        } else valid=!(addr&(reservation-1)) && read(addr,reservation,expected);
        if (!valid) {
          reservation=0;
          return fail("Ошибка резервирования памяти");
        }
        loadRegister(d,addr,expected);
        return true;
      }
      case 150: case 214: {
        bool ok=false;
        if (reservation==(x==150?4u:8u) && addr==reserved &&
            !bus.exchange(addr,reservation,expected,D,ok))
          return fail("Ошибка атомарной записи");
        reservation=0;
        field(0,(ok?2:0)|c.xer_so);
        return true;
      }
      case 598: case 854: case 982: std::atomic_thread_fence(std::memory_order_seq_cst); return true;
      case 54: case 86: case 246: case 278: case 470: return true; // cache hints
      case 1014:
        for (W i=0; i<128; i+=8) if (!write((addr&~127u)+i,8,0)) return false;
        return true;
      case 21: case 53: return memory(58+(x>>5&1),addr,d,a);
      case 23: case 55: return memory(32+(x>>5&1),addr,d,a);
      case 87: case 119: return memory(34+(x>>5&1),addr,d,a);
      case 149: case 181: return memory(62+(x>>5&1),addr,d,a);
      case 151: case 183: return memory(36+(x>>5&1),addr,d,a);
      case 215: case 247: return memory(38+(x>>5&1),addr,d,a);
      case 279: case 311: return memory(40+(x>>5&1),addr,d,a);
      case 341: case 373: return memory(60+(x>>5&1),addr,d,a);
      case 343: case 375: return memory(42+(x>>5&1),addr,d,a);
      case 407: case 439: return memory(44+(x>>5&1),addr,d,a);
      case 535: case 567: case 599: case 631:
      case 663: case 695: case 727: case 759: return memory(48+((x-535)>>5),addr,d,a);
      case 983: return write(addr,4,W(std::bit_cast<U>(c.f[d])));
      case 534: case 790: case 532:
        if (!read(addr,x==534?4:x==790?2:8,v)) return false;
        loadRegister(d,addr,x==534?__builtin_bswap32(W(v)):x==790?__builtin_bswap16(uint16_t(v)):__builtin_bswap64(v));
        return true;
      case 662: return write(addr,4,__builtin_bswap32(W(D)));
      case 918: return write(addr,2,__builtin_bswap16(uint16_t(D)));
      case 660: return write(addr,8,__builtin_bswap64(D));
      case 597: case 725: case 533: case 661: {
        bool immediate=x==597 || x==725;
        unsigned n=immediate ? (b?b:32) : (c.xer()&127);
        if (immediate) addr=W(a?A:0);
        W words[32]{};
        for (unsigned i=0;i<n;++i) {
          unsigned s=24-8*(i%4);
          if (x<640) {
            if (!read(addr+i,1,v)) return false;
            words[i/4]|=W(v)<<s;
          } else if (!write(addr+i,1,c.r[(d+i/4)&31]>>s)) return false;
        }
        if (x<640) for (unsigned i=0;i<(n+3)/4;++i) loadRegister((d+i)&31,addr+4*i,words[i]);
        return true;
      }
      case 6: case 7: case 38: case 39: case 71: case 103: case 135: case 167:
      case 199: case 231: case 359: case 487: case 519: case 551: case 647:
      case 679: case 775: case 807: case 903: case 935:
        return vectorMemory(d,addr,x);
      case 24: v=(B&32)?0:W(D)<<(B&31); break;
      case 27: v=(B&64)?0:D<<(B&63); break;
      case 26: v=std::countl_zero(W(D)); break;
      case 58: v=std::countl_zero(D); break;
      case 28: v=D&B; break;
      case 60: v=D&~B; break;
      case 124: v=~(D|B); break;
      case 284: v=~(D^B); break;
      case 316: v=D^B; break;
      case 412: v=D|~B; break;
      case 444:
        if constexpr (requires { bus.spin(pc); }) {
          if (word==0x7ffffb78 || word==0x7c210b78) bus.spin(pc);
        }
        v=D|B;
        break;
      case 476: v=~(D&B); break;
      case 536: v=(B&32)?0:W(D)>>(B&31); break;
      case 539: v=(B&64)?0:D>>(B&63); break;
      case 792: case 824: case 794: case 826: case 827: {
        bool wide=x!=792 && x!=824;
        unsigned k=x==824?b:x>=826?b|((x&1)<<5):unsigned(B&(wide?127:63));
        U z=wide?D:sx(W(D));
        v=k>=64 ? U(S(z)>>63) : U(S(z)>>k);
        c.xer_ca=S(z)<0 && (k>=64 || (z&((U(1)<<k)-1)));
        break;
      }
      case 922: v=U(S(int16_t(D))); break;
      case 954: v=U(S(int8_t(D))); break;
      case 986: v=sx(W(D)); break;
      default: {
        dest=d;
        bool ov=false;
        switch (x&511) {
          case 8: case 40: case 136: case 200: case 232:
          case 10: case 266: case 138: case 202: case 234: case 104: {
            unsigned t=x&511;
            bool sub=t==8 || t==40 || t==136 || t==200 || t==232 || t==104;
            U right=(t==200 || t==202 || t==104)?0:(t==232 || t==234)?~U(0):B;
            U carry=(t==8 || t==40 || t==104)?1:(t==10 || t==266)?0:c.xer_ca;
            v=sum(sub?~A:A,right,carry,t!=40 && t!=266 && t!=104,oe);
            ov=c.xer_ov;
            break;
          }
          case 9: v=U((__uint128_t(A)*B)>>64); break;
          case 11: v=(U(W(A))*W(B))>>32; break;
          case 73: v=U((__int128_t(S(A))*S(B))>>64); break;
          case 75: v=U((S(I(A))*I(B))>>32); break;
          case 233: v=A*B; ov=__int128_t(S(A))*S(B)!=S(v); break;
          case 235: v=sx(W(A*B)); ov=S(I(A))*I(B)!=S(v); break;
          case 457: ov=!B; v=ov?0:A/B; break;
          case 459: ov=!W(B); v=ov?0:W(A)/W(B); break;
          case 489: ov=!B || (A==(U(1)<<63) && B==~U(0)); v=ov?0:U(S(A)/S(B)); break;
          case 491: ov=!W(B) || (W(A)==0x80000000u && I(B)==-1); v=ov?0:U(S(I(A)/I(B))); break;
          default: return fail("Неподдерживаемая команда X");
        }
        if (oe) { c.xer_ov=ov; c.xer_so|=ov; }
      }
    }
    c.r[dest]=v;
    if (rc) record(v);
    return true;
  }
  bool floating(unsigned d, unsigned a, unsigned b, unsigned x, bool single) {
    double A=c.f[a], B=c.f[b], C=c.f[word>>6&31], result=0;
    W status=c.fpscr_value();
    switch (single ? x&31 : x) {
      case 0: case 32: {
        W f=std::isunordered(A,B) ? 1 : A<B ? 8 : A>B ? 4 : 2;
        field(d>>2,f);
        c.set_fpscr_value((status&~0xf000u)|(f<<12));
        return true;
      }
      case 12: result=float(B); break;
      case 14: case 15: case 814: case 815: {
        double rounded;
        switch ((x&1) ? 1u : (status&3)) {
          case 1: rounded=std::trunc(B); break;
          case 2: rounded=std::ceil(B); break;
          case 3: rounded=std::floor(B); break;
          default: rounded=std::nearbyint(B);
        }
        S lo=x<16 ? INT32_MIN : INT64_MIN, hi=x<16 ? INT32_MAX : INT64_MAX;
        S n=std::isnan(rounded) || rounded<=double(lo) ? lo : rounded>=double(hi) ? hi : S(rounded);
        result=std::bit_cast<double>(U(n));
        break;
      }
      case 846: result=double(std::bit_cast<S>(B)); break;
      case 40: result=-B; break;
      case 72: result=B; break;
      case 136: result=-std::fabs(B); break;
      case 264: result=std::fabs(B); break;
      case 583: result=std::bit_cast<double>(U(status)); break;
      case 38: case 70: case 134: case 711: {
        W m=x==711 ? byteMask(word>>17) : x==134 ? 15u<<(28-4*(d>>2)) : 0x80000000u>>d;
        W v=x==711 ? W(std::bit_cast<U>(B)) : x==134 ? (word>>12&15)<<(28-4*(d>>2)) : x==38 ? m : 0;
        c.set_fpscr_value((status&~m)|(v&m));
        if (word&1) field(1,c.fpscr_value()>>28);
        return true;
      }
      default:
        switch (x&31) {
          case 18: result=A/B; break;
          case 20: result=A-B; break;
          case 21: result=A+B; break;
          case 22: result=std::sqrt(B); break;
          case 23: result=A>=0 ? C : B; break;
          case 24: result=1/B; break;
          case 25: result=A*C; break;
          case 26: result=1/std::sqrt(B); break;
          case 28: result=std::fma(A,C,-B); break;
          case 29: result=std::fma(A,C,B); break;
          case 30: result=-std::fma(A,C,-B); break;
          case 31: result=-std::fma(A,C,B); break;
          default: return fail("Неподдерживаемая команда FPU");
        }
    }
    c.f[d]=single ? double(float(result)) : result;
    if (word&1) field(1,c.fpscr_value()>>28);
    return true;
  }
  using Vec = std::array<W,4>;
  static unsigned byte(const Vec& v,unsigned i) { return v[i/4]>>(24-8*(i%4))&255; }
  static void put(Vec& v,unsigned i,unsigned val) {
    W s=24-8*(i%4);
    v[i/4]=(v[i/4]&~(255u<<s))|((val&255u)<<s);
  }
  Vec loadVec(unsigned i) {
    static_assert(sizeof(c.v[0])==16);
    Vec v;
    std::memcpy(v.data(),&c.v[i],16);
    return v;
  }
  void storeVec(unsigned i, const Vec& v) { std::memcpy(&c.v[i],v.data(),16); }
  bool vectorMemory(unsigned d, W addr, unsigned x) {
    Vec v{};
    bool store=(x&128)!=0;
    unsigned offset=addr&15;
    if (x==6 || x==38) {
      for (unsigned i=0;i<16;++i) put(v,i,i+(x==6?offset:16-offset));
      storeVec(d,v);
      return true;
    }
    unsigned first=0,n=16;
    if (x>=512) {
      if (x&32) { n=offset; first=16-offset; addr&=~15u; }
      else n-=offset;
    } else {
      auto kind=x&96;
      // Xenon element loads populate the complete aligned quadword. An
      // element store still writes only the addressed byte, half or word.
      n=!store?16:kind==0?1:kind==32?2:kind==64?4:16;
      addr&=~(n-1);
      first=addr&15;
    }
    if (store) v=loadVec(d);
    for (unsigned i=0;i<n;) {
      U u=0;
      if (n-i>=4 && !((first+i)&3)) {
        auto& lane=v[(first+i)/4];
        if (store) { if (!write(addr+i,4,lane)) return false; }
        else { if (!read(addr+i,4,u)) return false; lane=W(u); }
        i+=4;
      } else {
        if (store) { if (!write(addr+i,1,byte(v,first+i))) return false; }
        else { if (!read(addr+i,1,u)) return false; put(v,first+i,unsigned(u)); }
        ++i;
      }
    }
    if (!store) storeVec(d,v);
    return true;
  }
#include "Vector.hpp"
};
} // namespace forge
