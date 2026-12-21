import Foundation

enum DiscError: Error { case invalid, truncated }
struct XDVDFS {
    let file: FileHandle
    let partitionOffset: UInt64
    func read(_ offset: UInt64, _ count: Int) throws -> Data {
        try file.seek(toOffset: offset)
        guard let d = try file.read(upToCount: count), d.count == count else { throw DiscError.truncated }
        return d
    }
    static func le32(_ d: Data, _ i: Int) -> UInt32 {
        (0..<4).reduce(UInt32(0)) { $0 | (UInt32(d[i+$1]) << ($1*8)) }
    }
    func root() throws -> (sector: UInt32, size: UInt32) {
        let d = try read(partitionOffset + 32 * 2048, 2048)
        guard d.prefix(20) == Data("MICROSOFT*XBOX*MEDIA".utf8) else { throw DiscError.invalid }
        return (Self.le32(d,20), Self.le32(d,24))
    }
    struct Entry {
        let name: String
        let sector: UInt32
        let size: UInt32
        let directory: Bool
    }
    func entries(sector: UInt32, size: UInt32) throws -> [Entry] {
        guard size <= 32 * 1024 * 1024 else { throw DiscError.invalid }
        if size == 0 { return [] }
        let d = try read(partitionOffset + UInt64(sector)*2048, Int(size))
        var pending = [0], visited = Set<Int>(), result = [Entry]()
        while let i = pending.popLast() {
            guard i >= 0, i+2 <= d.count, visited.insert(i).inserted else { throw DiscError.invalid }
            // Xenia GDFX sector padding is a link to the next sector.
            if d[i] == 255 && d[i+1] == 255 {
                let next = (i / 2048 + 1) * 2048
                if i % 2048 != 0 && next < d.count { pending.append(next) }
                continue
            }
            guard i+14 <= d.count else { throw DiscError.invalid }
            let n = Int(d[i+13])
            guard n > 0, i+14+n <= d.count else { throw DiscError.invalid }
            let name = String(decoding: d[(i+14)..<(i+14+n)], as: UTF8.self)
            result.append(Entry(name:name, sector:Self.le32(d,i+4), size:Self.le32(d,i+8), directory:d[i+12]&16 != 0))
            for p in [i,i+2] {
                let child = Int(d[p]) | (Int(d[p+1]) << 8)
                if child != 0 { pending.append(child*4) }
            }
        }
        return result
    }
}
