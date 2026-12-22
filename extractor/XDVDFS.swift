// Reads the game partition of an Xbox 360 disc image.
import Foundation

struct DiscError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

struct DiscFile {
    let path: String
    let offset: UInt64
    let size: UInt64
}

final class Disc {
    private let handle: FileHandle
    private var base: UInt64 = 0
    private(set) var files: [DiscFile] = []
    private var seen = Set<UInt32>()

    init(url: URL) throws {
        handle = try FileHandle(forReadingFrom: url)
        // XGD3, XGD2, XGD1, plain XISO
        for candidate: UInt64 in [0x2080000, 0xFD90000, 0x18300000, 0] {
            guard let header = try? read(at: candidate + 0x10000, count: 28),
                  header.prefix(20) == Data("MICROSOFT*XBOX*MEDIA".utf8) else { continue }
            base = candidate
            try walk(sector: le32(header, 20), size: le32(header, 24), folder: "", depth: 0)
            return
        }
        throw DiscError("Это не образ диска Xbox 360 (или архив внутри не распакован).")
    }

    private func read(at offset: UInt64, count: Int) throws -> Data {
        try handle.seek(toOffset: offset)
        guard let data = try handle.read(upToCount: count), data.count == count else {
            throw DiscError("Образ обрезан или повреждён.")
        }
        return data
    }

    private func le32(_ d: Data, _ at: Int) -> UInt32 {
        (0..<4).reduce(0) { $0 | UInt32(d[d.startIndex + at + $1]) << (8 * $1) }
    }

    private func walk(sector: UInt32, size: UInt32, folder: String, depth: Int) throws {
        if size == 0 { return }
        guard depth < 32, size < 16 << 20, seen.insert(sector).inserted else {
            throw DiscError("Неверная структура папок на диске.")
        }
        let table = try read(at: base + UInt64(sector) * 2048, count: Int(size))
        var pending = [0]
        var visited = Set<Int>()
        while let pos = pending.popLast() {
            guard visited.insert(pos).inserted, pos + 14 <= table.count else { continue }
            let left = Int(le32(table, pos) & 0xFFFF), right = Int(le32(table, pos) >> 16)
            if left == 0xFFFF { continue }  // padding
            let start = le32(table, pos + 4), length = le32(table, pos + 8)
            let flags = table[pos + 12], nameLength = Int(table[pos + 13])
            guard pos + 14 + nameLength <= table.count,
                  let name = String(data: table.subdata(in: pos + 14 ..< pos + 14 + nameLength), encoding: .isoLatin1),
                  !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\"), !name.contains("\0")
            else { throw DiscError("Недопустимое имя файла на диске.") }
            let path = folder + name
            if flags & 0x10 != 0 {
                try walk(sector: start, size: length, folder: path + "/", depth: depth + 1)
            } else {
                files.append(DiscFile(path: path, offset: base + UInt64(start) * 2048, size: UInt64(length)))
            }
            if left != 0 { pending.append(left * 4) }
            if right != 0 { pending.append(right * 4) }
        }
    }

    func extract(to destination: URL, progress: (UInt64, UInt64) -> Void) throws {
        let total = files.reduce(0) { $0 + $1.size }
        var done: UInt64 = 0
        let manager = FileManager.default
        for file in files {
            let target = destination.appendingPathComponent(file.path)
            try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard manager.createFile(atPath: target.path, contents: nil) else {
                throw DiscError("Не удалось создать \(file.path). Проверь свободное место.")
            }
            let out = try FileHandle(forWritingTo: target)
            defer { try? out.close() }
            var copied: UInt64 = 0
            while copied < file.size {
                try autoreleasepool {
                    let count = Int(min(file.size - copied, 4 << 20))
                    try out.write(contentsOf: read(at: file.offset + copied, count: count))
                    copied += UInt64(count)
                    done += UInt64(count)
                }
                progress(done, total)
            }
        }
    }
}
