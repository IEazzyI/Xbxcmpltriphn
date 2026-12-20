#include "VectorPacking.hpp"
  // Normalize VMX128 encodings to equivalent VMX operations when possible.
  bool vector(unsigned d,unsigned a,unsigned b) {
    W op=word>>26, f=word&2047, imm=a, k=word>>6&31;
    bool dot=false;
    unsigned shift=k&15;
    if (op==4 && (f&3)==3 && !(f&16)) {
      switch (f>>4) {
        case 0: case 4: case 8: case 12: case 24: case 28: case 44: case 60:
        case 64: case 68: case 80: case 84: case 96: case 100: case 112: case 116:
          return vectorMemory(d|((f&12)<<3),W((a?c.r[a]:0)+c.r[b]),(f&0x7f0)/2+((f&0x7f0)<128?6:7));
      }
    }
    if (op!=4 || (f&16)) {
      d|=(word&12)<<3;
      a|=(word&32)|((word&1024)>>4);
      b|=(word&3)<<5;
      k=d;
      W key=(f>>6&15)*4+(f>>4&1);
      if (op==4) f=0x2c;
      else if (op==5) {
        if (!(f&0x210)) { f=0x2b; k=word>>6&7; }
        else switch (key) {
          case 1: f=0xa; break;
          case 5: f=0x4a; break;
          case 9: f=0x800; break;
          case 13: f=0x801; break;
          case 17: f=0x2e; break;
          case 21: f=0x802; break;
          case 25: case 29: f=key==25?0x803:0x804; break;
          case 33: f=0x404; break;
          case 37: f=0x444; break;
          case 41: f=0x504; break;
          case 45: f=0x484; break;
          case 49: f=0x4c4; break;
          case 53: f=0x2a; break;
          case 57: f=0x40c; break;
          case 61: f=0x44c; break;
          case 32: case 36: case 40: case 44:
          case 48: case 52: case 56: case 60: {
            static constexpr W narrow[]={0x18e,0x10e,0x1ce,0x14e,0x00e,0x08e,0x04e,0x0ce};
            f=narrow[(key-32)/4];
            break;
          }
          default: return fail("Неподдерживаемая команда VMX128");
        }
      } else {
        // VX128_3 has a seven-bit operation, VX128_4 uses two of
        // those bits for rotation. Decode both before the broader forms.
        if ((f&0x7f0)==0x7f0) {
          Vec out{};
          if (!unpackD3D(loadVec(b),imm>>2,out)) return fail("Неизвестный формат vupkd3d128");
          storeVec(d,out);
          return true;
        }
        if ((f&0x730)==0x610 || (f&0x730)==0x710) {
          Vec src=loadVec(b),out=loadVec(d);
          unsigned rotate=(f>>6)&3;
          if (f&0x100) {
            for (unsigned i=0;i<4;++i) if (imm&(8u>>i)) out[i]=src[(i+rotate)&3];
          } else if (!packD3D(src,imm,rotate,out)) {
            return fail("Неизвестный формат или маска vpkd3d128");
          }
          storeVec(d,out);
          return true;
        }
        W t=f>>4;
        if ((t&99)==33) { f=0x805; imm|=(t&28)<<3; }
        else if (!(t&1) && (t&57)<=32) {
          static constexpr W cmp[]={0xc6,0x1c6,0x2c6,0x3c6,0x86};
          f=cmp[(t>>3)&7];
          dot=t&4;
        } else switch (t) {
          case 35: f=0x3ca; break;
          case 39: f=0x38a; break;
          case 43: f=0x34a; break;
          case 47: f=0x30a; break;
          case 51: f=0x2ca; break;
          case 55: f=0x20a; break;
          case 59: f=0x28a; break;
          case 63: f=0x24a; break;
          case 99: f=0x10a; break;
          case 103: f=0x14a; break;
          case 107: f=0x18a; break;
          case 111: f=0x1ca; break;
          case 115: f=0x28c; break;
          case 119: f=0x38c; break;
          case 122: f=0x24e; break;
          case 126: f=0x2ce; break;
          default:
            switch (key) {
              case 5: f=0x84; break;
              case 13: f=0x184; break;
              case 21: f=0x384; break;
              case 29: f=0x284; break;
              case 40: f=0x40a; break;
              case 44: f=0x44a; break;
              case 48: f=0x8c; break;
              case 52: f=0x18c; break;
              case 56: f=0x20e; break;
              case 60: f=0x28e; break;
              default: return fail("Неподдерживаемая команда VMX128");
            }
        }
      }
    } else if ((f&63)>=42 && (f&63)<=47) f&=63;
    else if ((f&63)==6) { dot=f&1024; f&=1023; }
    Vec A=loadVec(a),B=loadVec(b),C=loadVec(k),R{};
    auto fp=[](W v){return std::bit_cast<float>(v);};
    auto bits=[](float v){return std::bit_cast<W>(v);};
    W simm=W(I(imm<<27)>>27);
    if (f==0x604) {
      std::memcpy(R.data(),&c.vscr_vec,16);
      R[3] |= c.vscr_sat;
    } else if (f==0x644) {
      std::memcpy(&c.vscr_vec,B.data(),16);
      c.vscr_sat=B[3]&1;
      return true;
    } else if ((f&~0x1c0u)==0xe) {
      R=packInteger(A,B,f);
    } else if ((f&~0xc0u)==0x20e) {
      R=unpackInteger(B,f);
    } else if (f==0x40c || f==0x44c) {
      unsigned amount=(B[3]>>3)&15;
      for (unsigned i=0;i<16;++i) {
        unsigned j = f==0x40c ? i+amount : i-amount;
        if (j<16) put(R,i,byte(A,j));
      }
    } else if (f==0x2b || f==0x2c || f==0x20c || f==0x24c || f==0x30c || f==0x34c ||
        f==0 || f==0x400 || f==6 || f==0x0c || f==0x10c) {
      for (unsigned i=0;i<16;++i) {
        W j=f==0x2b ? byte(C,i)&31 : i+shift;
        W v=j<16?byte(A,j):byte(B,j-16);
        if (f==0x20c) v=byte(B,imm&15);
        if (f==0x24c) v=byte(B,(imm&7)*2+i%2);
        if (f==0x30c) v=simm;
        if (f==0x34c) v=simm>>((1-i%2)*8);
        if (f==0) v=byte(A,i)+byte(B,i);
        if (f==0x400) v=byte(A,i)-byte(B,i);
        if (f==6) v=byte(A,i)==byte(B,i)?255:0;
        if (f==0x0c || f==0x10c) v=byte(i%2?B:A,i/2+(f==0x0c?0:8));
        put(R,i,v);
      }
    } else if (f==0x803 || f==0x804) {
      float dotProduct=0;
      for (unsigned i=0;i<(f==0x803?3u:4u);++i)
        dotProduct=std::fma(fp(A[i]),fp(B[i]),dotProduct);
      R.fill(bits(dotProduct));
    } else for (unsigned i=0;i<4;++i) {
      W u=A[i],v=B[i],w=C[i];
      float X=fp(u),Y=fp(v),Z=fp(w);
      W& r=R[i];
      switch (f) {
        case 0x2a: r=(u&~w)|(v&w); break;
        case 0x2e: r=bits(std::fma(X,Z,Y)); break;
        case 0x2f: r=bits(std::fma(-X,Z,Y)); break;
        case 0x80: r=u+v; break;
        case 0x480: r=u-v; break;
        case 0x84: r=std::rotl(u,int(v&31)); break;
        case 0x184: r=u<<(v&31); break;
        case 0x284: r=u>>(v&31); break;
        case 0x384: r=W(I(u)>>(v&31)); break;
        case 0x8c: r=(i&1?B:A)[i/2]; break;
        case 0x18c: r=(i&1?B:A)[i/2+2]; break;
        case 0x28c: r=B[imm&3]; break;
        case 0x38c: r=simm; break;
        case 0x404: r=u&v; break;
        case 0x444: r=u&~v; break;
        case 0x484: r=u|v; break;
        case 0x4c4: r=u^v; break;
        case 0x504: r=~(u|v); break;
        case 0x86: r=u==v?~0u:0; break;
        case 0x286: r=u>v?~0u:0; break;
        case 0x386: r=I(u)>I(v)?~0u:0; break;
        case 0xc6: r=X==Y?~0u:0; break;
        case 0x1c6: r=X>=Y?~0u:0; break;
        case 0x2c6: r=X>Y?~0u:0; break;
        case 0x3c6:
          r=std::isunordered(X,Y) ? 0xc0000000u :
              ((X>Y ? 0x80000000u : 0u) | (X< -Y ? 0x40000000u : 0u));
          break;
        case 0xa: r=bits(X+Y); break;
        case 0x4a: r=bits(X-Y); break;
        case 0x10a: r=bits(1.f/Y); break;
        case 0x14a: r=bits(1.f/std::sqrt(Y)); break;
        case 0x18a: r=bits(std::exp2(Y)); break;
        case 0x1ca: r=bits(std::log2(Y)); break;
        case 0x20a: r=bits(std::nearbyint(Y)); break;
        case 0x24a: r=bits(std::trunc(Y)); break;
        case 0x28a: r=bits(std::ceil(Y)); break;
        case 0x2ca: r=bits(std::floor(Y)); break;
        case 0x30a: r=bits(std::ldexp(float(v),-int(imm))); break;
        case 0x34a: r=bits(std::ldexp(float(I(v)),-int(imm))); break;
        case 0x38a: case 0x3ca: {
          double y=std::ldexp(double(Y),int(imm));
          S low=f==0x38a?0:INT32_MIN, high=f==0x38a?S(UINT32_MAX):INT32_MAX;
          if (y>high || (low==0 ? y<=-1.0 : y<low)) c.vscr_sat=1;
          r=std::isnan(y)?0:W(y<low?low:y>high?high:S(y));
          break;
        }
        case 0x40a: r=bits(std::fmax(X,Y)); break;
        case 0x44a: r=bits(std::fmin(X,Y)); break;
        case 0x800: r=bits(X*Y); break;
        case 0x801: r=bits(std::fma(X,Y,Z)); break;
        case 0x802: r=bits(std::fma(-X,Y,Z)); break;
        case 0x805: r=B[(imm>>(6-2*i))&3]; break;
        default: return fail("Неподдерживаемая команда VMX");
      }
    }
    if (dot) field(6,(R[0]&R[1]&R[2]&R[3])==~0u ? 8 : (R[0]|R[1]|R[2]|R[3])==0 ? 2 : 0);
    storeVec(d,R);
    return true;
  }
