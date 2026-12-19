// Included inside Graph.cpp's private namespace. Both outputs use the same
// graph, branches, validation and guest ABI. x0 = GPRs, x1 = 64 KiB RAM.
// Scratch x9/x10/x15, LR x11, CTR x12, CR0 w13, instruction budget w14.
// x30 stays untouched: no host recursion even for recursive guest calls.
struct Emitter {
    using Label = uint64_t;
    static constexpr Label dispatch = 1ULL<<32, done = dispatch+1,
        timeout = done+1, unmapped = done+2, invalid = done+3;
    vector<U> &code;
    ostringstream cpp;
    map<Label,size_t> labels;
    vector<pair<size_t,Label>> fixups;
    explicit Emitter(vector<U> &buffer) : code(buffer) {}
    static Text reg(U r) { return "r[" + to_string(r) + "]"; }
    static Text label(U pc) { return "L" + hex32(pc); }
    void emit(U word) { code.push_back(word); }
    void mark(Label target) { labels[target] = code.size(); }
    void jump(Label target, int condition = -1) {
        fixups.emplace_back(code.size(),target);
        emit(condition < 0 ? 0x14000000 : 0x54000000 | U(condition));
    }
    void patch() {
        for (auto [pos,target] : fixups) {
            const int64_t diff = int64_t(labels.at(target)) - int64_t(pos);
            U &word = code[pos];
            const bool cond = word != 0x14000000;
            const int64_t limit = 1 << (cond ? 18 : 25);
            if (diff < -limit || diff >= limit)
                throw runtime_error("Переход ARM64 вне диапазона.");
            word |= (U(diff) & U(2*limit-1)) << (cond ? 5 : 0);
        }
    }
    void load(U r,U t = 9) { emit(0xf9400000 | r<<10 | t); }
    void save(U r,U t = 9) { emit(0xf9000000 | r<<10 | t); }
    void imm32(U t,U v) {
        emit(0x52800000 | (v & 65535)<<5 | t);
        if (v>>16) emit(0x72a00000 | (v>>16)<<5 | t);
    }
    void signed16(int32_t v) {
        emit(v < 0 ? 0x9280000a | U(~v)<<5 : 0xd280000a | U(v)<<5);
    }
    void compare(bool isSigned) {
        emit(0x6b0a013f); // cmp w9,w10
        emit(0x1a9f07ed | (isSigned ? 10u : 2u)<<12); // cset w13,lt/lo
        emit(0x1a9f07ef | (isSigned ? 13u : 9u)<<12); // cset w15,gt/hi
        emit(0x2a0f05ad); // orr w13,w13,w15,lsl #1
        cpp << "cr = compare32(x,y," << isSigned << ");\n";
    }
    void branch(const Node &n) {
        if (n.op == 18) {
            if (n.call()) {
                imm32(11,n.pc+4);
                cpp << "lr=" << hex32(n.pc+4) << "u; ";
            }
            jump(n.target());
            cpp << "goto " << label(n.target()) << ";\n";
        } else if (n.d == 16 || n.d == 18) {
            emit(0xf100058c); // subs x12,x12,#1
            jump(n.target(),n.d == 16 ? 1 : 0);
            cpp << "if (--ctr " << (n.d == 16 ? "!=" : "==") << " 0) goto "
                << label(n.target()) << ";\n";
        } else {
            const U value = n.a == 2 ? 0 : n.a+1;
            emit(0x71000dbf); // cmp w13,#3
            jump(invalid,0);
            emit(0x710001bf | value<<10);
            jump(n.target(),n.d == 12 ? 0 : 1);
            cpp << "if (cr==3) return 3;\nif (cr" << (n.d==12 ? "==" : "!=")
                << value << ") goto " << label(n.target()) << ";\n";
        }
    }
    void memory(const Node &n) {
        const bool ds = n.op >= 58;
        const bool update = (ds ? n.word : n.op) & 1;
        const bool store = n.op == 62 || (n.op >= 36 && n.op <= 39) || (n.op >= 44 && !ds);
        const U width = ds ? 8 : n.op >= 40 ? 2 : (n.op & 2) ? 1 : 4;
        const bool sign = n.op == 42 || n.op == 43;
        if ((ds && (n.word & 2)) || (update && (!n.a || (!store && n.a == n.d))))
            n.fail("Недопустимая форма доступа к памяти");
        const int32_t offset = signExtend(n.word & (ds ? ~3u : ~0u),16);
        if (n.a) load(n.a); else imm32(9,0);
        signed16(offset);
        emit(0x0b0a0129); // add w9,w9,w10 (32-bit guest address)
        imm32(10,65536-width);
        emit(0x6b0a013f); jump(unmapped,8); // unsigned higher
        emit(0x8b09002f); // add x15,x1,x9, only after range check
        cpp << "addr=uint32_t(" << (n.a ? reg(n.a) : "0u") << "+(" << offset
            << "));\nif (addr>" << 65536-width << "u) return 2;\n";
        const U rev = width==8 ? 0xdac00d4a : width==4 ? 0x5ac0094a : 0x5ac0054a;
        const U size = width==8 ? 3 : width==4 ? 2 : width==2 ? 1 : 0;
        if (store) {
            load(n.d,10);
            if (width>1) emit(rev);
            emit(0x390001ea | size<<30); // str[B/H] t10,[x15]
            cpp << "writeBE(ram+addr," << width << "," << reg(n.d) << ");\n";
        } else {
            emit(0x394001ea | size<<30);
            if (width>1) emit(rev);
            if (sign) emit(0x93403d4a); // sxth x10,w10
            save(n.d,10);
            cpp << reg(n.d) << "=readBE(ram+addr," << width << "," << sign << ");\n";
        }
        if (update) { save(n.a); cpp << reg(n.a) << "=addr;\n"; }
    }
    void extended(const Node &n) {
        if (n.word & 1) n.fail("Форма с записью CR не поддерживается");
        if ((n.xo == 339 || n.xo == 467) && (n.a == 8 || n.a == 9) && !n.b) {
            const U t = n.a == 8 ? 11 : 12;
            Text spr = n.a == 8 ? "lr" : "ctr";
            if (n.xo == 339) { save(n.d,t); cpp << reg(n.d) << "=" << spr << ";\n"; }
            else { load(n.d,t); cpp << spr << "=" << reg(n.d) << ";\n"; }
            return;
        }
        const bool logical = n.xo == 28 || n.xo == 444 || n.xo == 316 || n.xo == 124;
        const U src = logical ? n.d : n.a, dst = logical ? n.a : n.d;
        load(src); load(n.b,10);
        cpp << "x=" << reg(src) << "; y=" << reg(n.b) << ";\n";
        Text expr;
        switch (n.xo) {
        case 0: case 32:
            if (n.d) n.fail("Требуется сравнение слов CR0");
            compare(n.xo == 0); return;
        case 266: emit(0x8b0a0129); expr="x+y"; break;
        case 40: emit(0xcb090149); expr="y-x"; break;
        case 28: emit(0x8a0a0129); expr="x&y"; break;
        case 444: emit(0xaa0a0129); expr="x|y"; break;
        case 316: emit(0xca0a0129); expr="x^y"; break;
        case 124: emit(0xaa0a0129); emit(0xaa2903e9); expr="~(x|y)"; break;
        case 235: emit(0x9b2a7d29); expr="uint64_t(signedWord(x)*signedWord(y))"; break;
        default: n.fail("Расширенная инструкция не поддерживается");
        }
        save(dst);
        cpp << reg(dst) << "=" << expr << ";\n";
    }
    void instruction(const Node &n) {
        if (n.ret()) { jump(dispatch); cpp << "goto dispatch;\n"; return; }
        const U imm = n.word & 65535;
        const int32_t value = signExtend(imm,16);
        switch (n.op) {
        case 16: case 18: branch(n); break;
        case 7: case 14: case 15: {
            const bool mul = n.op == 7;
            if (n.a || mul) load(n.a); else imm32(9,0);
            signed16(value);
            if (mul) emit(0x9b0a7d29);
            else emit(n.op == 15 ? 0x8b0a4129 : 0x8b0a0129);
            save(n.d);
            cpp << reg(n.d) << "=" << (n.a || mul ? reg(n.a) : "0ULL")
                << (mul ? "*" : "+") << "(uint64_t(" << value << ")<<"
                << (n.op == 15 ? 16 : 0) << ");\n";
            break;
        }
        case 10: case 11:
            if (n.d) n.fail("Требуется сравнение слов CR0");
            load(n.a);
            if (n.op == 10) imm32(10,imm); else signed16(value);
            cpp << "x=" << reg(n.a) << "; y=uint64_t(" << (n.op==10 ? int(imm) : value) << ");\n";
            compare(n.op == 11); break;
        case 21: {
            if (n.word & 1) n.fail("rlwinm с записью CR не поддерживается");
            const U mb = n.word>>6 & 31, me = n.word>>1 & 31;
            const U left = ~0u >> mb, right = ~0u << (31-me);
            const U mask = mb<=me ? left & right : left | right;
            const U shift = (32-n.b)&31;
            load(n.d); emit(0x13890129 | shift<<10); // ror w9,w9,#shift
            imm32(10,mask); emit(0x0a0a0129); save(n.a);
            cpp << "x=uint32_t(" << reg(n.d) << "); " << reg(n.a) << "=((x<<"
                << n.b << ")|(x>>" << shift << "))&" << hex32(mask) << "u;\n";
            break;
        }
        case 24: case 25: case 26: case 27: {
            const U bits = imm << ((n.op&1) ? 16 : 0);
            load(n.d); imm32(10,bits);
            emit(n.op < 26 ? 0xaa0a0129 : 0xca0a0129); save(n.a);
            cpp << reg(n.a) << "=" << reg(n.d) << (n.op<26 ? "|" : "^") << hex32(bits) << "u;\n";
            break;
        }
        case 31: extended(n); break;
        default: memory(n); break;
        }
    }

    void translate(const Graph &g) {
        cpp << R"CPP(// XboxForge AOT. Caller supplies 32 GPRs and 65536 distinct RAM bytes.
#include <stdint.h>
static inline int64_t signedWord(uint64_t x) {
    return int64_t(uint32_t(x)^0x80000000u)-2147483648LL;
}
static inline unsigned compare32(uint64_t x,uint64_t y,bool sign) {
    const uint32_t bias=sign?0x80000000u:0;
    const auto a=uint32_t(x)^bias, b=uint32_t(y)^bias;
    return a==b?0:a<b?1:2;
}
static inline uint64_t readBE(uint8_t *p,unsigned n,bool sign) {
    uint64_t v=0;
    while(n--) v=(v<<8)|*p++;
    return sign && (v&32768) ? (v|~65535ULL) : v;
}
static inline void writeBE(uint8_t *p,unsigned n,uint64_t v) {
    while(n) { p[--n]=uint8_t(v); v>>=8; }
}
extern "C" uint32_t forge_entry(uint64_t *r,uint8_t *ram) {
    uint64_t lr=0xfffffffcu, ctr=0, x=0, y=0;
    uint32_t cr=3, budget=65536, addr=0;
)CPP";
        imm32(11,0xfffffffc); imm32(12,0); imm32(13,3); imm32(14,65536);
        jump(g.entry);
        cpp << "goto " << label(g.entry) << ";\n";
        for (const auto &[pc,n] : g.nodes) {
            mark(pc);
            cpp << label(pc) << ": if (!budget--) return 1;\n";
            emit(0x710005ce); // subs w14,w14,#1
            jump(timeout,3); // unsigned borrow
            instruction(n);
            // Non-terminating nodes always have pc+4 as the next sorted node.
        }
        mark(dispatch);
        emit(0x121e7569); // and w9,w11,#0xfffffffc
        cpp << "dispatch: switch (uint32_t(lr)&~3u) {\n";
        for (U pc : g.returns) {
            imm32(10,pc);
            emit(0x6b0a013f); jump(pc,0);
            cpp << "case " << hex32(pc) << "u: goto " << label(pc) << ";\n";
        }
        imm32(10,0xfffffffc); emit(0x6b0a013f); jump(invalid,1);
        cpp << "case 0xfffffffcu: return 0;\ndefault: return 3;\n}\n}\n";
        for (U status=0;status<4;++status) {
            mark(done+status);
            imm32(0,status); emit(0xd65f03c0);
        }
        patch();
    }
};
