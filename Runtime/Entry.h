#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
// Returns 0 on blr, 1 on budget exhaustion, 2 for unmapped RAM, 3 for invalid LR/CR0.
uint32_t forge_entry(uint64_t *registers, uint8_t *ram);
#ifdef __cplusplus
}
#endif
