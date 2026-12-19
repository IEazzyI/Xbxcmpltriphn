import Foundation
enum XEXError: Error { case malformed }
struct XEX {
    let flags: UInt32
    let executableOffset: UInt32
    let securityOffset: UInt32
    let headers: [UInt32: UInt32]
    init(file: FileHandle, origin: UInt64 = 0, size: UInt64? = nil) throws {
        let end = try file.seekToEnd()
        guard origin <= end else { throw XEXError.malformed }
        let length = size ?? (end - origin)
        guard length >= 24, length <= end - origin else { throw XEXError.malformed }
        try file.seek(toOffset: origin)
        guard let data = try file.read(upToCount: 24), data.count == 24,
              data.prefix(4) == Data("XEX2".utf8) else { throw XEXError.malformed }
        func word(_ d: Data, _ i: Int) -> UInt32 {
            d[i..<i+4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        }
        flags = word(data,4)
        executableOffset = word(data,8)
        securityOffset = word(data,16)
        let count = Int(word(data,20))
        
        guard count <= 65536, UInt64(executableOffset) <= length,
              UInt64(securityOffset) < length, 24 + count*8 <= Int(executableOffset) else { throw XEXError.malformed }
        try file.seek(toOffset: origin + 24)
        let table = try file.read(upToCount: count*8) ?? Data()
        guard table.count == count*8 else { throw XEXError.malformed }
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

struct ForgeResult {
    var log: String
    var output: URL?
    var ipa: URL?

    static func package(_ input: Data, log:String) throws -> ForgeResult {
        let binary = try Native.compile(input)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let out = folder.appendingPathComponent("entry.arm64.bin")
        try binary.write(to:out,options:.atomic)
        var result = ForgeResult(log:log+"ARM64 • \(binary.count) байт • одна функция",output:out)
        if let template = Bundle.main.url(forResource:"Runner",withExtension:"dat") {
            do {
                let game = input == Cartridge.pulse
                let dest = folder.appendingPathComponent(game ? "Pulse.ipa" : "PPC-Lab.ipa")
                try Cartridge.archive(template:Data(contentsOf:template),source:input,destination:dest)
                result.ipa = dest
                result.log += game ? "\nPulse готова к подписи." : "\nPPC Lab • тест регистров, без игровых сервисов Xbox."
            } catch { result.log += "\nIPA • " + error.localizedDescription }
        } else { result.log += "\nШаблон IPA отсутствует." }
        return result
    }

    static func build(_ url: URL) throws -> ForgeResult {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        var size = try file.seekToEnd()
        var origin: UInt64 = 0
        var log = url.lastPathComponent + "\n"
        func read(_ offset: UInt64, _ count: Int) throws -> Data {
            guard offset <= size, UInt64(count) <= size-offset else { throw XEXError.malformed }
            try file.seek(toOffset: origin + offset)
            guard let data = try file.read(upToCount: count), data.count == count else { throw XEXError.malformed }
            return data
        }
        do {
            let ext = url.pathExtension.lowercased()
            if ext == "iso" {
                var found = false
                for base: UInt64 in [0,0xfd90000,0x2080000,0x18300000] {
                    let disc = XDVDFS(file:file, partitionOffset:base)
                    guard let root = try? disc.root() else { continue }
                    let list = try disc.entries(sector:root.sector,size:root.size)
                    log += "XDVDFS • \(list.count)\n" + list.prefix(40).map(\.name).joined(separator:"\n") + "\n"
                    guard let item = list.first(where: { !$0.directory && $0.name.lowercased() == "default.xex" }) else {
                        throw CompileFailure("В корне нет default.xex")
                    }
                    origin = base + UInt64(item.sector)*2048
                    size = UInt64(item.size)
                    found = true
                    break
                }
                guard found else { throw CompileFailure("Раздел XDVDFS не найден") }
            }
            let input: Data
            if ext == "ppc" {
                guard size <= 65536 else { throw CompileFailure("Блок PPC больше 64 КиБ") }
                input = try read(0,Int(size))
            } else {
                let x = try XEX(file:file,origin:origin,size:size)
                log += "XEX2 • заголовков \(x.headers.count) • PE \(x.executableOffset) • flags \(x.flags) • security \(x.securityOffset)\n"
                guard let entry = x.entryPoint, let base = x.imageBase, entry >= base, entry % 4 == 0,
                      let info = x.headers[0x3ff], UInt64(info)+8 <= UInt64(x.executableOffset) else {
                    throw CompileFailure("Нет корректных адресов или описания формата XEX.")
                }
                log += String(format:"Entry %08X • Base %08X\n",entry,base)
                let format = try read(UInt64(info),8)
                guard format.suffix(4).allSatisfy({$0 == 0}) else {
                    throw CompileFailure("Сжатый или зашифрованный XEX не поддерживается.")
                }
                let pe = UInt64(x.executableOffset)
                guard try read(pe,2) == Data("MZ".utf8) else { throw CompileFailure("Нет сигнатуры MZ") }
                let start = pe + UInt64(entry-base)
                guard start < size else { throw XEXError.malformed }
                let count = Int(min(65536,size-start)) & ~3
                input = try read(start,count)
            }
            return try package(input,log:log)
        } catch is XEXError { return ForgeResult(log:log+"Некорректный XEX2 или границы файла.") }
        catch { return ForgeResult(log:log+error.localizedDescription) }
    }
}
