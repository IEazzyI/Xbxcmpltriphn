import Foundation

// Initial integer instruction subset. Unsupported opcodes fail explicitly.
enum PPCError: Error { case unsupported(UInt32) }
enum PPCInstruction: Equatable {
    case addImmediate(Int, Int, Int16)
    case orImmediate(Int, Int, UInt16)
    case branch(Int32, Bool, Bool)
    static func decode(_ w: UInt32) throws -> Self {
        let a = Int((w >> 21) & 31), b = Int((w >> 16) & 31)
        switch w >> 26 {
        case 14: return .addImmediate(a,b,Int16(bitPattern: UInt16(truncatingIfNeeded:w)))
        case 24: return .orImmediate(b,a,UInt16(truncatingIfNeeded:w))
        case 18:
            let d = Int32(bitPattern: w & 0x03fffffc)
            return .branch((d << 6) >> 6, w & 2 != 0, w & 1 != 0)
        default: throw PPCError.unsupported(w)
        }
    }
}
