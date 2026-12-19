#include "Forge.h"
#include <cstdio>
#include <map>
#include <set>
#include <stdexcept>
#include <string>
#include <vector>
#include <sstream>
using namespace std;

struct ForgeProduct {
    string message, source;
    vector<uint32_t> code;
};

namespace {
using U = uint32_t;
using Text = string;
Text hex32(U v) {
    char buf[16];
    snprintf(buf, sizeof buf, "0x%08X", v);
    return buf;
}
int32_t signExtend(U x, unsigned width) {
    const U sign = 1u << (width - 1);
    return int32_t(x & (sign - 1)) - int32_t(x & sign);
}

struct Node {
    U pc, word, op, d, a, b, xo;
    Node(U p, U w) : pc(p), word(w), op(w >> 26), d(w >> 21 & 31),
        a(w >> 16 & 31), b(w >> 11 & 31), xo(w >> 1 & 1023) {}
    bool ret() const { return word == 0x4e800020; }
    bool call() const { return op == 18 && (word & 1); }
    U target() const {
        return pc + signExtend(word & ~3u, op == 18 ? 26 : 16);
    }
    [[noreturn]] void fail(const Text &reason) const {
        throw runtime_error("PPC " + hex32(pc) + " • " + hex32(word) + " • " + reason);
    }
};

// Only direct edges and their continuations enter the graph. No scan through
// literals, no recursive traversal and no guest-controlled host branch address.
struct Graph {
    map<U,Node> nodes;
    set<U> functions, returns;
    U entry;
    Graph(const uint8_t *data, size_t size, U base, U start) : entry(start) {
        if (!data || !size || size > 131072 || (size | base | start) & 3 ||
            uint64_t(base) + size > 0xfffffffcULL)
            throw runtime_error("Нужен выровненный блок PPC до 128 КиБ.");
        functions.insert(start);
        vector<U> work{start};
        bool hasReturn = false;
        while (!work.empty()) {
            U pc = work.back();
            work.pop_back();
            if (nodes.count(pc)) continue;
            if (pc < base || pc - base >= size)
                throw runtime_error("Переход за границы кода • " + hex32(pc));
            const uint8_t *p = data + (pc - base);
            U w = U(p[0]) << 24 | U(p[1]) << 16 | U(p[2]) << 8 | p[3];
            Node n(pc,w);
            nodes.emplace(pc,n);
            if (n.ret()) { hasReturn = true; continue; }
            if (n.op == 18 || n.op == 16) {
                if (w & 2) n.fail("Абсолютный переход не поддерживается");
                if (n.op == 16 && ((w & 1) ||
                    !(((n.d == 4 || n.d == 12) && n.a < 3) ||
                      ((n.d == 16 || n.d == 18) && !n.a))))
                    n.fail("Условие перехода не поддерживается");
                work.push_back(n.target());
                if (n.call()) {
                    functions.insert(n.target());
                    returns.insert(pc + 4);
                    if (returns.size() > 256) n.fail("Больше 256 мест вызова");
                } else if (n.op == 18) continue;
            } else if (!(n.op == 7 || n.op == 10 || n.op == 11 ||
                         n.op == 14 || n.op == 15 || n.op == 21 ||
                         (n.op >= 24 && n.op <= 27) || n.op == 31 ||
                         (n.op >= 32 && n.op <= 45) || n.op == 58 || n.op == 62))
                n.fail("Инструкция не поддерживается");
            work.push_back(pc+4);
        }
        if (!hasReturn) throw runtime_error("Нет достижимого blr.");
    }
};

#include "Emit.hpp"
}

extern "C" ForgeProduct *forge_compile(const uint8_t *data, size_t size, U base, U entry) {
    auto *p = new ForgeProduct;
    try {
        Graph graph(data,size,base,entry);
        Emitter out(p->code);
        out.translate(graph);
        p->source = out.cpp.str();
        p->message = "Функций: " + to_string(graph.functions.size()) +
            " • инструкций: " + to_string(graph.nodes.size()) +
            " • вызовов: " + to_string(graph.returns.size());
        if (p->code.size() > 65536)
            p->message += "\nARM64 больше секции IPA. Доступен экспорт кода.";
    } catch (const exception &e) {
        p->code.clear();
        p->source.clear();
        p->message = e.what();
    }
    return p;
}
extern "C" void forge_release(ForgeProduct *p) { delete p; }
extern "C" const char *forge_message(const ForgeProduct *p) { return p->message.c_str(); }
extern "C" const char *forge_source(const ForgeProduct *p) { return p->source.c_str(); }
extern "C" const uint8_t *forge_bytes(const ForgeProduct *p) {
    return reinterpret_cast<const uint8_t *>(p->code.data());
}
extern "C" size_t forge_length(const ForgeProduct *p) { return p->code.size()*4; }
