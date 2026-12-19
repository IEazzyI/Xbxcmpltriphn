#include <cassert>
#include <cstdint>
#include <cstdio>
#include <cstring>
extern "C" {
    using Program = uint32_t(uint64_t*,uint8_t*);
    Program sum10, pulse, timeout, badstore, crossEnd, badlr, badcr, earlier,
            words, signedLoop, nested, mathOps, skip;
}
int main() {
    uint64_t r[32] = {};
    uint8_t ram[65536] = {};
    r[1] = 0xff00;
    assert(sum10(r,ram)==0 && r[1]==0xff00 && r[3]==55 && r[4]==0);
    assert(ram[0x23]==55 && ram[0x20]==0 && ram[0xfef7]==0xfc);
    assert(sum10(r,ram)==0 && r[3]==110);
    assert(earlier(r,ram)==0 && r[3]==111);
    assert(nested(r,ram)==0 && r[3]==118);
    assert(timeout(r,ram)==1);
    memset(ram,0x5a,sizeof ram);
    assert(badstore(r,ram)==2);
    assert(crossEnd(r,ram)==2);
    for (auto v:ram) assert(v==0x5a);
    assert(badlr(r,ram)==3 && badcr(r,ram)==3);
    assert(words(r,ram)==0 && r[4]==128 && r[5]==UINT64_MAX-1 && r[6]==65534);
    assert(r[7]==0x8001fffe && r[8]==0x7fff8);
    assert(signedLoop(r,ram)==0 && r[3]==0);
    assert(mathOps(r,ram)==0 && r[4]==6 && r[5]==UINT64_MAX-11 && r[6]==1);
    assert(skip(r,ram)==0);
    for(int cursor=0;cursor<=100;cursor++) for(int target=12;target<=88;target++) {
        r[3]=cursor; r[4]=target; r[5]=7; r[6]=3; r[8]=2;
        const bool hit=cursor>=target-9 && cursor<=target+9;
        assert(pulse(r,ram)==0 && r[5]==(hit?11:7) && r[6]==(hit?4:0));
        assert(r[7]==hit && r[8]==(hit?2:1));
    }
    puts("PASS calls, stack, bounds, loops, arithmetic and 7777 Pulse cases");
}
