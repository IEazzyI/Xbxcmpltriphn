#pragma once
#import <Foundation/Foundation.h>

// NSString's %s interprets a C string using the system encoding. The
// interpreter's diagnostics are always UTF-8, regardless of device locale.
static inline NSString *ForgeCPUMessage(unsigned pc, unsigned word, const char *reason) {
    NSString *detail = reason ? [NSString stringWithUTF8String:reason] : nil;
    if (!detail.length) detail = @"Ошибка выполнения";
    return [NSString stringWithFormat:@"PowerPC • %@\nPC %08X • %08X", detail, pc, word];
}
