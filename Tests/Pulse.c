#include "../Runtime/Entry.h"
#include <assert.h>
#include <stdio.h>
int main(void) {
    for (int cursor=0;cursor<=100;cursor++) {
        for(int target=12;target<=88;target++) {
            uint64_t r[32] = {0};
            r[3]=cursor; r[4]=target; r[5]=7; r[6]=3; r[8]=2;
            static uint8_t ram[65536];
            assert(forge_entry(r, ram)==0);
            int hit = cursor>=target-9 && cursor<=target+9;
            assert(r[5]==(hit?11:7) && r[6]==(hit?4:0));
            assert(r[7]==hit && r[8]==(hit?2:1));
        }
    }
    puts("7777 native PPC scoring cases passed");
}
