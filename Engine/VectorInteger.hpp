  // Element zero is the most significant element of the first guest word.
  // Read A, B and C from snapshots, even for instructions such as vmrghh v0,v0,v13.
  template<unsigned bits>
  static W lane(const Vec& v, unsigned i) {
    static_assert(bits==8 || bits==16 || bits==32);
    constexpr unsigned count=32/bits;
    return (v[i/count] >> ((count-1-i%count)*bits)) & (~W(0)>>(32-bits));
  }

  template<unsigned bits>
  static void setLane(Vec& v, unsigned i, W x) {
    constexpr unsigned count=32/bits;
    constexpr W mask=~W(0)>>(32-bits);
    unsigned sh=(count-1-i%count)*bits;
    W& w=v[i/count];
    w=(w&~(mask<<sh)) | ((x&mask)<<sh);
  }

  template<unsigned bits>
  static S signedLane(W x) {
    constexpr W sign=1u<<(bits-1);
    return S(x^sign)-sign;
  }

  // All sums, differences and products fit in 64 bits before narrowing.
  // VSCR[SAT] is sticky until cleared by mtvscr.
  W saturate(S value, unsigned bits, bool asSigned) {
    S low=asSigned ? -(S(1)<<(bits-1)) : 0;
    S high=(S(1)<<(bits-asSigned))-1;
    if (value>=low && value<=high) return W(value);
    c.vscr_sat=1;
    return W(value<low ? low : high);
  }

  template<unsigned bits>
  bool integerLanes(W op, const Vec& a, const Vec& b, unsigned imm, Vec& out) {
    constexpr unsigned count=128/bits;
    constexpr W mask=~W(0)>>(32-bits);
    auto apply=[&](auto operation) {
      for (unsigned i=0;i<count;++i)
        setLane<bits>(out,i,W(operation(lane<bits>(a,i),lane<bits>(b,i))));
      return true;
    };
    auto sv=[](W v) { return signedLane<bits>(v); };
    switch (op) {
      case 0x00c: case 0x10c: { // vmrgh[b,h,w], vmrgl[b,h,w]
        unsigned first=op==0x00c ? 0 : count/2;
        for (unsigned i=0;i<count/2;++i) {
          setLane<bits>(out,2*i,  lane<bits>(a,first+i));
          setLane<bits>(out,2*i+1,lane<bits>(b,first+i));
        }
        return true;
      }
      case 0x20c: case 0x30c: {
        W value=op==0x20c ? lane<bits>(b,imm&(count-1)) : W(signedLane<5>(imm));
        for (unsigned i=0;i<count;++i) setLane<bits>(out,i,value);
        return true;
      }
      case 0x000: return apply([](W x,W y){ return x+y; });
      case 0x400: return apply([](W x,W y){ return x-y; });
      case 0x200: return apply([&](W x,W y){ return saturate(S(x)+y,bits,false); });
      case 0x600: return apply([&](W x,W y){ return saturate(S(x)-y,bits,false); });
      case 0x300: return apply([&](W x,W y){ return saturate(sv(x)+sv(y),bits,true); });
      case 0x700: return apply([&](W x,W y){ return saturate(sv(x)-sv(y),bits,true); });
      case 0x002: return apply([](W x,W y){ return x>y ? x : y; });
      case 0x102: return apply([&](W x,W y){ return sv(x)>sv(y) ? x : y; });
      case 0x202: return apply([](W x,W y){ return x<y ? x : y; });
      case 0x302: return apply([&](W x,W y){ return sv(x)<sv(y) ? x : y; });
      case 0x402: return apply([](W x,W y){ return (U(x)+y+1)>>1; });
      case 0x502: return apply([&](W x,W y){ return (sv(x)+sv(y)+1)>>1; });
      case 0x006: return apply([](W x,W y){ return x==y ? mask : 0u; });
      case 0x206: return apply([](W x,W y){ return x>y ? mask : 0u; });
      case 0x306: return apply([&](W x,W y){ return sv(x)>sv(y) ? mask : 0u; });
      case 0x004: return apply([](W x,W y){
        unsigned shift=y&(bits-1);
        return (x<<shift) | (x>>((bits-shift)&(bits-1)));
      });
      case 0x104: return apply([](W x,W y){ return x<<(y&(bits-1)); });
      case 0x204: return apply([](W x,W y){ return x>>(y&(bits-1)); });
      case 0x304: return apply([&](W x,W y){ return sv(x)>>(y&(bits-1)); });
      default: return false;
    }
  }

  template<unsigned bits>
  static void multiplyWide(W op, const Vec& a, const Vec& b, Vec& out) {
    unsigned parity=(op&0x200) ? 0 : 1;
    for (unsigned i=0;i<64/bits;++i) {
      W x=lane<bits>(a,2*i+parity), y=lane<bits>(b,2*i+parity);
      W product=(op&0x100) ? W(signedLane<bits>(x)*signedLane<bits>(y)) : x*y;
      setLane<2*bits>(out,i,product);
    }
  }

  void multiplyAdd(W op, const Vec& a, const Vec& b, const Vec& add, Vec& out) {
    if (op<=0x22) {
      for (unsigned i=0;i<8;++i) {
        W x=lane<16>(a,i), y=lane<16>(b,i), z=lane<16>(add,i);
        if (op==0x22) {
          setLane<16>(out,i,x*y+z);
        } else {
          S product=signedLane<16>(x)*signedLane<16>(y);
          if (op==0x21) product+=0x4000;
          setLane<16>(out,i,saturate((product>>15)+signedLane<16>(z),16,true));
        }
      }
      return;
    }
    for (unsigned i=0;i<4;++i) {
      S sum=op>=0x28 ? S(I(add[i])) : S(add[i]);
      if (op==0x24 || op==0x25) { // vmsumubm, vmsummbm
        for (unsigned j=4*i;j<4*i+4;++j) {
          W x=lane<8>(a,j);
          sum+=(op==0x25 ? signedLane<8>(x) : S(x))*lane<8>(b,j);
        }
      } else {
        for (unsigned j=2*i;j<2*i+2;++j) {
          W x=lane<16>(a,j), y=lane<16>(b,j);
          sum+=op>=0x28 ? signedLane<16>(x)*signedLane<16>(y) : S(x)*y;
        }
      }
      out[i]=(op==0x27 || op==0x29) ? saturate(sum,32,op==0x29) : W(sum);
    }
  }

  void sumAcross(W op, const Vec& a, const Vec& b, Vec& out) {
    if (op==0x688 || op==0x788) {
      // Two partial sums occupy words 1 and 3. A full sum occupies word 3.
      unsigned span=op==0x688 ? 2 : 4;
      for (unsigned i=0;i<4;i+=span) {
        S sum=I(b[i+span-1]);
        for (unsigned j=i;j<i+span;++j) sum+=I(a[j]);
        out[i+span-1]=saturate(sum,32,true);
      }
    } else {
      for (unsigned i=0;i<4;++i) {
        S sum=op==0x608 ? S(b[i]) : S(I(b[i]));
        if (op==0x648) {
          sum+=signedLane<16>(a[i]>>16)+signedLane<16>(a[i]&65535);
        } else {
          for (unsigned j=4*i;j<4*i+4;++j) {
            W x=lane<8>(a,j);
            sum+=op==0x608 ? S(x) : signedLane<8>(x);
          }
        }
        out[i]=saturate(sum,32,op!=0x608);
      }
    }
  }

  bool integerVector(W f, const Vec& a, const Vec& b, const Vec& add, unsigned imm, Vec& out) {
    switch (f) {
      case 0x180: case 0x580: // vaddcuw and vsubcuw (no borrow)
        for (unsigned i=0;i<4;++i)
          out[i]=f==0x180 ? W((U(a[i])+b[i])>>32) : W(a[i]>=b[i]);
        return true;
      case 0x1c4: case 0x2c4: { // vsl and vsr across all 128 bits
        unsigned n=b[3]&7;
        for (unsigned i=0;i<4;++i) {
          if (!n) out[i]=a[i];
          else if (f==0x1c4) out[i]=(a[i]<<n) | (i<3 ? a[i+1]>>(32-n) : 0);
          else out[i]=(a[i]>>n) | (i>0 ? a[i-1]<<(32-n) : 0);
        }
        return true;
      }
      case 0x008: case 0x108: case 0x208: case 0x308:
        multiplyWide<8>(f,a,b,out);
        return true;
      case 0x048: case 0x148: case 0x248: case 0x348:
        multiplyWide<16>(f,a,b,out);
        return true;
      case 0x20: case 0x21: case 0x22: case 0x24: case 0x25:
      case 0x26: case 0x27: case 0x28: case 0x29:
        multiplyAdd(f,a,b,add,out);
        return true;
      case 0x608: case 0x648: case 0x688: case 0x708: case 0x788:
        sumAcross(f,a,b,out);
        return true;
      case 0x30e: // vpkpx takes alpha bit 0 and the upper five bits of RGB.
        for (unsigned i=0;i<8;++i) {
          W px=(i<4 ? a : b)[i%4];
          setLane<16>(out,i,((px>>9)&0xfc00) | ((px>>6)&0x3e0) | ((px>>3)&31));
        }
        return true;
      case 0x34e: case 0x3ce:
        for (unsigned i=0;i<4;++i) {
          W px=lane<16>(b,i+(f==0x34e ? 0 : 4));
          out[i]=(px&0x8000 ? 0xff000000u : 0) | ((px&0x7c00)<<6) |
                 ((px&0x03e0)<<3) | (px&31);
        }
        return true;
    }
    // The size field is shared by the byte, halfword and word operations.
    W op=f&~0xc0u;
    switch (f&0xc0) {
      case 0x00: return integerLanes<8>(op,a,b,imm,out);
      case 0x40: return integerLanes<16>(op,a,b,imm,out);
      case 0x80: return integerLanes<32>(op,a,b,imm,out);
      default: return false;
    }
  }
