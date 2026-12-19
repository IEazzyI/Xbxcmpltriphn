#pragma once
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct ForgeProduct ForgeProduct;
ForgeProduct *forge_compile(const uint8_t *data, size_t size, uint32_t base, uint32_t entry);
void forge_release(ForgeProduct *p);
const char *forge_message(const ForgeProduct *p);
const char *forge_source(const ForgeProduct *p);
const uint8_t *forge_bytes(const ForgeProduct *p);
size_t forge_length(const ForgeProduct *p);
#ifdef __cplusplus
}
#endif
