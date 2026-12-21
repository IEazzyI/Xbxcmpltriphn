#pragma once
#include "../Engine/StaticImage.hpp"
#include <array>
#include <vector>
#include <algorithm>
#include <span>
#include <stdexcept>

namespace forge::aot {

// Branch displacements and BO tests adapted from ReXGlue's Instruction,
// src/codegen/ppc/instruction.{h,cpp} (BSD-3, see Credits.txt). Decode
// directly from big-endian guest words rather than C++ bitfield layout.
constexpr W ignoreConditions=0x14;
constexpr W destination(W pc,W op) {
  int32_t delta=(op>>26)==18 ? int32_t((op>>2)<<8)>>6 :
                               int32_t((op>>2)<<18)>>16;
  return ((op&2)?0u:pc)+W(delta);
}
constexpr bool branchOp(W w) {
  W op=w>>26, x=(w>>1)&1023;
  return op==18 || op==16 || (op==19 && (x==16 || x==528));
}

// Scalar ARM64 leaves use x0 = GPR array, x1 = &LR, x2 = &CTR,
// w3 = CR, w4 = SO, w5 = continuation. No guest memory pointers,
// branches to guest data, stack manipulation or writable code pages.
// A leaf returns CR:next_pc. The kernel owns all non-register effects.
struct Emitter {
  std::vector<W>& out;
  void emit(W v) { out.push_back(v); }
  void read(unsigned dst,unsigned reg,unsigned base=0) {
    emit(0xf9400000u|(reg<<10)|(base<<5)|dst);
  }
  void write(unsigned src,unsigned reg,unsigned base=0) {
    emit(0xf9000000u|(reg<<10)|(base<<5)|src);
  }
  void move(unsigned dst,unsigned src) { emit(0xaa0003e0u|(src<<16)|dst); }
  void literal(unsigned dst,W value,bool sign=false) {
    W hi=value>>16,lo=value&65535;
    if (sign && (value>>31)) {
      emit(0x92800000u|((~lo&65535)<<5)|dst);
      if (hi!=65535) emit(0xf2a00000u|(hi<<5)|dst);
    } else {
      emit(0xd2800000u|(lo<<5)|dst);
      if (hi) emit(0xf2a00000u|(hi<<5)|dst);
    }
  }
  void bin(W operation,unsigned dst,unsigned left,unsigned right) {
    emit(operation|(right<<16)|(left<<5)|dst);
  }
  void compare(bool wide,bool sign,unsigned field) {
    bin(wide?0xeb000000:0x6b000000,31,9,10); // cmp
    literal(11,2);
    literal(12,4);
    // CSEL if GT/HI, then LT/LO. MOVZ preserves flags.
    emit(0x1a800000u|(11<<16)|((sign?12u:8u)<<12)|(12<<5)|11);
    literal(12,8);
    emit(0x1a800000u|(11<<16)|((sign?11u:3u)<<12)|(12<<5)|11);
    bin(0x2a000000,11,11,4);
    unsigned bit=28-4*field;
    emit(0x33000000u|(((32-bit)&31)<<16)|(3<<10)|(11<<5)|3); // bfi w3,w11,#bit,#4
  }
  void branch(W pc,W word) {
    W op=word>>26,bo=(word>>21)&31,bi=(word>>16)&31,x=(word>>1)&1023;
    if (op==19) read(10,0,x==16?1:2); // read the old LR before link
    if (word&1) { emit(0x2a0503e5); write(5,0,1); }
    std::array<size_t,2> exits{};
    unsigned n=0;
    if (op!=18 && (bo&ignoreConditions)!=ignoreConditions) {
      if (!(bo&4)) {
        read(9,0,2);
        emit(0xd1000529); // sub x9,x9,#1
        write(9,0,2);
        exits[n++]=out.size();
        emit(((bo&2)?0xb5000000u:0xb4000000u)|9); // cbnz/cbz x9,return
      }
      if (!(bo&16)) {
        exits[n++]=out.size();
        emit(((bo&8)?0x36000000u:0x37000000u)|((31-bi)<<19)|3); // tbz/tbnz w3
      }
    }
    if (op==19) emit(0x121e7545); // and w5,w10,#0xfffffffc
    else literal(5,destination(pc,word));
    for (unsigned i=0;i<n;i++) out[exits[i]]|=W(out.size()-exits[i])<<5;
  }
  void finish() {
    emit(0x2a0503e5); // zero-extend w5 before packing
    emit(0xaa0380a0); // orr x0,x5,x3,lsl #32
    emit(0xd65f03c0); // ret
  }
  // Return false without emitting bytes when a shared helper is required.
  bool append(W pc,W word) {
    unsigned op=word>>26,d=word>>21&31,a=word>>16&31,b=word>>11&31;
    unsigned x=(word>>1)&1023,imm=word&65535;
    if (branchOp(word)) { branch(pc,word); return true; }
    if (op==14 || op==15) {
      literal(9,op==14?W(int16_t(imm)):(imm<<16),true);
      if (a) { read(10,a); bin(0x8b000000,9,9,10); }
      write(9,d); return true;
    }
    if (op>=24 && op<=27) {
      read(9,d);
      if (imm) {
        literal(10,imm<<((op&1)*16));
        bin(op<26?0xaa000000:0xca000000,9,9,10);
      }
      write(9,a); return true;
    }
    if (op==10 || op==11 || (op==31 && (x==0 || x==32))) {
      read(9,a);
      if (op==31) read(10,b);
      else literal(10,op==10?imm:W(int16_t(imm)),op==11);
      compare((d&1)!=0,op==11 || (op==31 && x==0),d>>2);
      return true;
    }
    if (op==21 && !(word&1)) {
      unsigned mb=(word>>6)&31,me=(word>>1)&31;
      if (mb>me) return false;
      read(9,d);
      emit(0x13800000u|(9<<16)|(((32-b)&31)<<10)|(9<<5)|9); // ror w9,w9,#n
      W mask=(~W(0)>>mb)&(~W(0)<<(31-me));
      if (mask!=~W(0)) { literal(10,mask); bin(0x0a000000,9,9,10); }
      write(9,a); return true;
    }
    if (op!=31 || (word&1)) return false;
    if (x==339 || x==467) {
      unsigned spr=a|(b<<5);
      if (spr!=8 && spr!=9) return false;
      if (x==339) { read(9,0,spr-7); write(9,d); }
      else { read(9,d); write(9,0,spr-7); }
      return true;
    }
    if (x==266 || x==40 || x==235 || x==233) {
      read(9,a); read(10,b);
      if (x==266) bin(0x8b000000,9,9,10);
      else if (x==40) bin(0xcb000000,9,10,9);
      else {
        bin(x==235?0x1b007c00:0x9b007c00,9,9,10);
        if (x==235) emit(0x93407d29); // sxtw x9,w9
      }
      write(9,d); return true;
    }
    if (x==922 || x==954 || x==986 || x==26 || x==58) {
      read(9,d);
      if (x==26 || x==58) emit(x==26?0x5ac01129:0xdac01129);
      else emit(0x93400129u|((x==922?15:x==954?7:31)<<10));
      write(9,a); return true;
    }
    W operation;
    switch (x) {
      case 28: operation=0x8a000000; break;
      case 60: operation=0x8a200000; break;
      case 124: operation=0xaa000000; break;
      case 316: operation=0xca000000; break;
      case 444:
        if (word==0x7ffffb78 || word==0x7c210b78) return false;
        operation=0xaa000000; break;
      default: return false;
    }
    read(9,d);
    if (d!=b) read(10,b);
    bin(operation,9,9,d==b?9:10);
    if (x==124) emit(0xaa2903e9); // mvn x9,x9
    write(9,a); return true;
  }
};
} // namespace forge::aot
