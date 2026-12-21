#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
// Called synchronously by one worker. A zero return cancels the job.
typedef int32_t (*RPProgress)(void*,double,const char*);
typedef struct { uint32_t entry, title, emitted, missing, imports, padding, nativeBytes; } RPResult;
int32_t rp_compile(const char *input,const char *output,const char *resources,
                   RPResult *stats,void *opaque,RPProgress update,char *error,uint32_t capacity);
#ifdef __cplusplus
}
#endif
