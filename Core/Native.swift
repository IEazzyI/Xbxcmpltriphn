import Foundation

struct CompileFailure: LocalizedError {
    let reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}

// AArch64 leaf ABI: x0 points to 32 host-endian UInt64 GPRs.
// No executable allocation. Only forward direct branches and leaf returns.
enum Native {
    static func compile(_ data: Data) throws -> Data {
        let bytes = Array(data)
        guard !bytes.isEmpty, bytes.count <= 65536, bytes.count % 4 == 0 else {
            throw CompileFailure("Нужен блок PPC от 4 до 65536 байт, кратный 4.")
        }
        var code = [UInt32]()
        var pc = 0
        while pc < bytes.count {
            let w = bytes[pc..<pc+4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            let d = (w >> 21) & 31, a = (w >> 16) & 31, b = (w >> 11) & 31
            let op = w >> 26
            let error = CompileFailure(String(format:"PPC +0x%04X • 0x%08X не поддерживается", UInt32(pc), w))
            func load(_ r: UInt32, _ t: UInt32) { code.append(0xf9400000 | (r << 10) | t) }
            func save(_ r: UInt32) { code.append(0xf9000009 | (r << 10)) }
            if w == 0x4e800020 {
                code.append(0xd65f03c0)
                return code.withUnsafeBytes { Data($0) }
            }
            switch op {
            case 18:
                guard case let .branch(offset,false,false) = try PPCInstruction.decode(w),
                      offset > 0, pc + Int(offset) < bytes.count else { throw error }
                pc += Int(offset)
                continue
            case 14,15,24,25,26,27:
                let add = op < 16
                let high = op & 1 == 1
                let imm = w & 65535
                if add && a == 0 { code.append(0xaa1f03e9) }
                else { load(add ? a : d,9) }
                let negative = add && imm >= 32768
                let bits = negative ? 65536 - imm : imm
                code.append(0xd280000a | (high ? 0x200000 : 0) | (bits << 5))
                if add { code.append(negative ? 0xcb0a0129 : 0x8b0a0129) }
                else { code.append(op < 26 ? 0xaa0a0129 : 0xca0a0129) }
                save(add ? d : a)
            case 31:
                guard w & 1 == 0 else { throw error }
                let xo = (w >> 1) & 1023
                load(xo == 266 || xo == 40 ? a : d,9)
                load(b,10)
                switch xo {
                case 266: code.append(0x8b0a0129)
                case 40: code.append(0xcb090149)
                case 28: code.append(0x8a0a0129)
                case 444: code.append(0xaa0a0129)
                case 316: code.append(0xca0a0129)
                default: throw error
                }
                save(xo == 266 || xo == 40 ? d : a)
            default: throw error
            }
            pc += 4
        }
        throw CompileFailure("Не найден возврат blr в пределах блока.")
    }
}
