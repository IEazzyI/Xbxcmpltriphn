import Foundation
enum XEXError: Error { case malformed }
struct XEX {
    let flags: UInt32
    let executableOffset: UInt32
    let securityOffset: UInt32
    let headers: [UInt32: UInt32]
    init(file: FileHandle) throws {
        try file.seek(toOffset: 0)
        guard let data = try file.read(upToCount: 24), data.count == 24,
              data.prefix(4) == Data("XEX2".utf8) else { throw XEXError.malformed }
        func word(_ d: Data, _ i: Int) -> UInt32 {
            d[i..<i+4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        }
        flags = word(data,4)
        executableOffset = word(data,8)
        securityOffset = word(data,16)
        let count = Int(word(data,20))
        let length = try file.seekToEnd()
        guard count <= 65536, UInt64(executableOffset) <= length,
              UInt64(securityOffset) < length, UInt64(24 + count*8) <= length else { throw XEXError.malformed }
        try file.seek(toOffset: 24)
        guard let table = try file.read(upToCount: count*8), table.count == count*8 else { throw XEXError.malformed }
        var result = [UInt32:UInt32]()
        for i in 0..<count {
            let key = word(table,i*8)
            guard result[key] == nil else { throw XEXError.malformed }
            result[key] = word(table,i*8+4)
        }
        headers = result
    }
    var entryPoint: UInt32? { headers[0x00010100] }
    var imageBase: UInt32? { headers[0x00010201] }
}
