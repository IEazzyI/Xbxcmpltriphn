import Foundation

// Emits C source for straight-line PPC blocks. Host clang can compile this
// to ARM64 ahead of time. Branches require a future CFG dispatcher.
enum AOTError: Error { case branchRequiresCFG }
enum AOT {
    static func emit(_ words: [UInt32]) throws -> String {
        var lines = ["#include <stdint.h>", "void block(uint64_t r[32]) {"]
        for word in words {
            switch try PPCInstruction.decode(word) {
            case let .addImmediate(d,a,i):
                let base = a == 0 ? "UINT64_C(0)" : "r[\(a)]"
                lines.append("r[\(d)] = \(base) + (uint64_t)(int64_t)(\(i));")
            case let .orImmediate(d,s,i):
                lines.append("r[\(d)] = r[\(s)] | UINT64_C(\(i));")
            case .branch: throw AOTError.branchRequiresCFG
            }
        }
        lines.append("}")
        return lines.joined(separator: "\n")
    }
}
