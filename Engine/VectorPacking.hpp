  // Vector lanes are in guest order. All source words must be read before
  // updating a destination, including when the two registers are identical.
  static W unpackSigned(W fieldBits, unsigned width) {
    const W sign = 1u << (width - 1);
    const W value = fieldBits & (2 * sign - 1);
    // VUPKD3D uses biased float bit patterns. The most negative code is NaN.
    return value == sign ? 0x7fc00000u : 0x40400000u + ((value ^ sign) - sign);
  }

  static W expandHalf(W half) {
    // Xenon flushes subnormals to signed zero and allows exponent 31.
    W sign = (half & 0x8000u) << 16, mag = half & 0x7fffu;
    return sign | (mag < 0x400 ? 0 : 0x38000000u + (mag << 13));
  }

  static W narrowHalf(W bits) {
    W sign = (bits >> 16) & 0x8000u, mag = bits & 0x7fffffffu;
    if (mag < 0x38800000u) return sign;
    if (mag >= 0x47ffe000u) return sign | 0x7fffu;
    return sign | ((mag - 0x38000000u) >> 13);
  }

  static bool unpackD3D(const Vec& src, unsigned type, Vec& out) {
    const W tail = src[3];
    switch (type) {
      case 0: {  // ARGB to RGBA
        constexpr unsigned shifts[] = {16,8,0,24};
        for (unsigned i=0;i<4;++i) out[i]=0x3f800000u | ((tail>>shifts[i])&255u);
        break;
      }
      case 1: case 3: case 4: case 5: {
        const bool halves = type == 3 || type == 5;
        const unsigned count = type < 4 ? 2 : 4;
        out = {0,0,0,0x3f800000u};
        for (unsigned i=0;i<count;++i) {
          W h = (src[4-count/2+i/2] >> ((1-i%2)*16)) & 65535;
          out[i] = halves ? expandHalf(h) : unpackSigned(h,16);
        }
        break;
      }
      case 2: case 6: {  // 2:10:10:10 and 4:20:20:20
        const unsigned width = type == 2 ? 10 : 20;
        const U value = type == 2 ? U(tail) : (U(src[2])<<32) | tail;
        for (unsigned i=0;i<3;++i) out[i] = unpackSigned(W(value>>(i*width)),width);
        out[3] = 0x3f800000u | W(value>>(3*width));
        break;
      }
      default: return false;
    }
    return true;
  }

  W packField(W bits, unsigned width, bool signedField) {
    W mask = (1u<<width)-1, bound = signedField ? mask>>1 : mask;
    W low = signedField ? 0x40400000u-bound : 0x40400000u;
    W high = 0x40400000u+bound;
    // A NaN maps to the reserved code without setting the sticky SAT flag.
    if ((bits&0x7fffffffu)>0x7f800000u) return signedField ? bound+1 : 0;
    if (bits<low || (bits>>31)) { c.vscr_sat=1; bits=low; }
    if (bits>high) { c.vscr_sat=1; bits=high; }
    return bits & mask;
  }

  bool packD3D(const Vec& src, unsigned imm, unsigned shift, Vec& dest) {
    unsigned type=imm>>2, mode=imm&3;
    if (!mode || type==7) return false;
    U packed=0;
    switch (type) {
      case 0: {
        constexpr unsigned shifts[] = {16,8,0,24};
        for (unsigned i=0;i<4;++i) packed |= U(packField(src[i],8,false))<<shifts[i];
        break;
      }
      case 1: case 3: case 4: case 5: {
        unsigned count = type < 4 ? 2 : 4;
        for (unsigned i=0;i<count;++i) {
          W part = (type==3 || type==5) ? narrowHalf(src[i]) : packField(src[i],16,true);
          packed = (packed<<16) | part;
        }
        break;
      }
      case 2: case 6: {
        unsigned width = type==2 ? 10 : 20;
        for (unsigned i=0;i<3;++i)
          packed |= U(packField(src[i],width,true))<<(i*width);
        packed |= U(packField(src[3],type==2 ? 2 : 4,false))<<(3*width);
        break;
      }
    }
    if (mode==3 && shift==3) {
      dest[3]=W(packed>>32);
    } else {
      dest[3-shift]=W(packed);
      if (mode>1 && shift<3) dest[2-shift]=W(packed>>32);
    }
    return true;
  }

  // VMX and VMX128 integer narrowing share the same lane order and saturation.
  Vec packInteger(const Vec& a, const Vec& b, W op) {
    const unsigned width = op&0x40 ? 16 : 8;
    const bool inSigned = op&0x100, outSigned = inSigned && (op&0x80);
    const S low = outSigned ? -(S(1)<<(width-1)) : 0;
    const S high = (S(1)<<(width-outSigned))-1;
    Vec out{};
    for (unsigned i=0;i<128/width;++i) {
      const Vec& in = i<64/width ? a : b;
      W raw = in[(i*width/16)&3];
      if (width==8) raw = (raw >> ((1-i%2)*16)) & 65535;
      S val = inSigned ? (width==8 ? S(int16_t(raw)) : S(I(raw))) : S(raw);
      if ((op&0x180) && (val<low || val>high)) {
        val = val<low ? low : high;
        c.vscr_sat=1;
      }
      if (width==8) put(out,i,W(val));
      else out[i/2] |= (W(val)&65535u)<<((1-i%2)*16);
    }
    return out;
  }

  static Vec unpackInteger(const Vec& b, W op) {
    Vec out{};
    const unsigned base = op&0x80 ? 2 : 0;
    for (unsigned i=0;i<4;++i) {
      if (op&0x40) {
        out[i] = W(int16_t(b[base+i/2]>>((1-i%2)*16)));
      } else {
        unsigned pair = base*4 + i*2;
        out[i] = (W(int8_t(byte(b,pair)))<<16) | uint16_t(int8_t(byte(b,pair+1)));
      }
    }
    return out;
  }
