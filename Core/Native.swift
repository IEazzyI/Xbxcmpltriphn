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
        // Only reachable code is translated. Each edge moves strictly forward.
        var targets = Set<Int>()
        var labels = [Int:Int]()
        var fixups = [(Int,Int)]()
        var live = true
        while pc < bytes.count {
            if !live {
                guard let next = targets.min() else { break }
                pc = next
                live = true
            }
            targets.remove(pc)
            labels[pc] = code.count
            let w = bytes[pc..<pc+4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
            let d = (w >> 21) & 31, a = (w >> 16) & 31, b = (w >> 11) & 31
            let op = w >> 26
            let error = CompileFailure(String(format:"PPC +0x%04X • 0x%08X не поддерживается", UInt32(pc), w))
            func load(_ r: UInt32, _ t: UInt32) { code.append(0xf9400000 | (r << 10) | t) }
            func save(_ r: UInt32) { code.append(0xf9000009 | (r << 10)) }
            if w == 0x4e800020 {
                code.append(0xd65f03c0)
                live = false
                pc += 4
                continue
            }
            switch op {
            case 18:
                guard case let .branch(offset,false,false) = try PPCInstruction.decode(w),
                      offset > 0, pc + Int(offset) < bytes.count else { throw error }
                let target = pc + Int(offset)
                if targets.isEmpty { pc = target; continue }
                fixups.append((code.count, target))
                code.append(0x14000000)
                targets.insert(target)
                live = false
            case 10,11:
                // Fuse CR0 word comparison with its only consumer. Do not
                // accept a separate bc that could read stale host flags.
                guard d == 0, pc + 8 <= bytes.count, !targets.contains(pc+4) else { throw error }
                let bc = bytes[pc+4..<pc+8].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                let bo = (bc >> 21) & 31, bi = (bc >> 16) & 31
                let distance = Int(bc & 0xfffc)
                guard bc >> 26 == 16, bc & 3 == 0, bo == 12 || bo == 4, bi < 3,
                      distance > 0, distance < 32768, pc+4+distance < bytes.count else { throw error }
                load(a,9)
                let imm = w & 65535
                if op == 11 && imm >= 32768 {
                    code.append(0x1280000a | ((65535-imm) << 5)) // movn w10
                } else { code.append(0x5280000a | (imm << 5)) }
                code.append(0x6b0a013f) // cmp w9,w10
                let conditions: [UInt32] = op == 10 ? [3,8,0] : [11,12,0]
                let condition = conditions[Int(bi)] ^ (bo == 4 ? 1 : 0)
                pc += 4
                targets.insert(pc + distance)
                fixups.append((code.count,pc + distance))
                code.append(0x54000000 | condition)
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
        guard !live, targets.isEmpty else { throw CompileFailure("Один из путей не заканчивается blr.") }
        for (index, target) in fixups {
            guard let dest = labels[target], dest > index, dest-index < 262144 else {
                throw CompileFailure("Недопустимая цель перехода.")
            }
            let shift = code[index] == 0x14000000 ? 0 : 5
            code[index] |= UInt32(dest-index) << shift
        }
        return code.withUnsafeBytes { Data($0) }
    }
}
