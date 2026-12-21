import CryptoKit
import Foundation

enum ForgeGame {
    private struct Profile: Decodable {
        let name: String
        let title: String
        let media: String
        let sha256: String
        let starts: [UInt32]
    }
    // A disc can be many gigabytes. Only the directory and the original
    // executable are read. Never create a duplicate of the game in Documents.
    private static func module(_ url: URL) throws -> (Data, String, String) {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let length = try file.seekToEnd()
        var start: UInt64 = 0, count = length
        if url.pathExtension.lowercased() == "iso" {
            var found = false
            for base: UInt64 in [0, 0xfd90000, 0x2080000, 0xfb20, 0x20600, 0x18300000] {
                guard base + 33 * 2048 <= length else { continue }
                let disc = XDVDFS(file: file, partitionOffset: base)
                guard let root = try? disc.root(),
                      let list = try? disc.entries(sector: root.sector, size: root.size) else { continue }
                let candidates = list.filter { !$0.directory && $0.name.lowercased() == "default.xex" }
                guard candidates.count == 1, let entry = candidates.first else { continue }
                start = base + UInt64(entry.sector) * 2048
                count = UInt64(entry.size)
                found = true
                break
            }
            guard found else { throw CompileFailure("В разделе XDVDFS не найден единственный default.xex.") }
        }
        guard count >= 24, start <= length, count <= length - start else {
            throw CompileFailure("Файл XEX неполный. Проверь, закончено ли копирование игры.")
        }
        guard count <= 96 << 20 else { throw CompileFailure("Модуль XEX больше 96 МиБ.") }
        guard let header = try? XEX(file: file, origin: start, size: count),
              let location = header.headers[0x40006], UInt64(location)+24 <= UInt64(header.executableOffset),
              header.entryPoint != nil else { throw CompileFailure("Не найден исполняемый модуль Xbox 360 с Title ID.") }
        try file.seek(toOffset: start)
        guard let xex = try file.read(upToCount: Int(count)), xex.count == Int(count) else {
            throw CompileFailure("Не удалось прочитать XEX целиком.")
        }
        func id(_ offset: Int) -> String {
            let at = Int(location) + offset
            return xex[at..<(at+4)].map { String(format:"%02X", $0) }.joined()
        }
        return (xex, id(12), id(0))
    }

    static func build(_ url: URL) throws -> ForgeResult {
        let (xex, title, media) = try module(url)
        var profile = Data()
        var label = "Стандартный анализ PowerPC"
        if let src = Bundle.main.url(forResource:"Profiles",withExtension:"json") {
            let profiles = try JSONDecoder().decode([Profile].self, from: Data(contentsOf:src))
            let digest = SHA256.hash(data:xex).map { String(format:"%02x", $0) }.joined()
            if let item = profiles.first(where: { $0.title == title && $0.media == media && $0.sha256 == digest }) {
                profile = item.starts.withUnsafeBytes { Data($0) }
                label = item.name + " • версия XEX подтверждена"
            } else if profiles.contains(where: { $0.title == title }) {
                label += " • другая версия XEX, подсказки отключены"
            }
        }
        guard let image = XFEngine.module(xex), !image.isEmpty else {
            throw CompileFailure("Ядро Xbox 360 не открыло XEX для компиляции. Проверь формат и размер образа (до 64 МиБ).")
        }
        let dir = LocalFiles.documents.appendingPathComponent("Сборки",isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let suffix = UUID().uuidString.prefix(8)
        let dest = dir.appendingPathComponent("XboxForge-\(title)-\(media)-\(suffix).ipa")
        let report = XFEngine.build(xex, image:image, profile:profile, output:dest)
        guard report.hasPrefix("Xbox 360 •"), FileManager.default.fileExists(atPath:dest.path) else {
            throw CompileFailure(report)
        }
        return ForgeResult(log:"\(label)\n\(report)\nГотово • Сборки/\(dest.lastPathComponent)", ipa:dest)
    }
}
