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
    var cpp: URL?

    static func package(_ input: Data, log:String, base:UInt32 = 0, entry:UInt32 = 0) throws -> ForgeResult {
        let product = try Native.translate(input,base:base,entry:entry)
        let binary = product.binary
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at:folder,withIntermediateDirectories:true)
        let out = folder.appendingPathComponent("entry.arm64.bin")
        try binary.write(to:out,options:.atomic)
        let source = folder.appendingPathComponent("entry.cpp")
        try product.source.write(to:source,atomically:true,encoding:.utf8)
        var result = ForgeResult(log:log+product.report+"\nARM64 • \(binary.count) байт",output:out,cpp:source)
        if let template = Bundle.main.url(forResource:"Runner",withExtension:"dat") {
            do {
                let game = product.isPulse
                let dest = folder.appendingPathComponent(game ? "Pulse.ipa" : "PPC-Lab.ipa")
                try Cartridge.archive(template:Data(contentsOf:template),product:product,destination:dest)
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
            var ext = url.pathExtension.lowercased()
            if size >= 4, try read(0,4) == Data("XEX2".utf8), ext != "ppc" { ext = "xex" }
            if ext == "iso" || (ext != "ppc" && ext != "xex" && size >= 67584) {
                var found = false
                for base: UInt64 in [0,0xfd90000,0x2080000,0xfb20,0x20600,0x18300000] {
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
            var codeBase: UInt32 = 0, startPC: UInt32 = 0
            if ext == "ppc" {
                guard size <= 65536 else { throw CompileFailure("Блок PPC больше 64 КиБ") }
                input = try read(0,Int(size))
            } else {
                let x = try XEX(file:file,origin:origin,size:size)
                log += "XEX2 • заголовков \(x.headers.count) • PE \(x.executableOffset) • flags \(x.flags) • security \(x.securityOffset)\n"
                func header(_ pos: UInt32,_ n:Int) throws -> Data {
                    guard UInt64(pos) + UInt64(n) <= UInt64(x.executableOffset) else { throw XEXError.malformed }
                    return try read(UInt64(pos),n)
                }
                func u32(_ bytes:Data,_ i:Int) -> UInt32 {
                    bytes[i..<i+4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
                }
                if let exec = x.headers[0x40006] {
                    let id = try header(exec,24)
                    let title = u32(id,12), v = u32(id,4)
                    if title == 0x5553088c { log += "Far Cry 3 • Xbox 360\n" }
                    log += String(format:"Title ID %08X • Media ID %08X\n",title,u32(id,0))
                    log += "Версия \(v >> 28).\((v >> 24) & 15).\((v >> 8) & 65535).\(v & 255) • диск \(id[18])/\(id[19])\n"
                }
                if let imports = x.headers[0x103ff] {
                    let desc = try header(imports,12)
                    let length = Int(u32(desc,0)), names = Int(u32(desc,4))
                    guard names <= 65536, names + 12 <= length,
                          UInt64(imports)+UInt64(length) <= UInt64(x.executableOffset) else { throw XEXError.malformed }
                    let libs = try header(imports,12+names).dropFirst(12).split(separator:0).prefix(24)
                    let namesList = libs.map { String(decoding:$0.prefix(80),as:UTF8.self) }
                    log += "Библиотеки: " + namesList.joined(separator:", ") + "\n"
                }
                guard let entry = x.entryPoint, let base = x.imageBase, entry >= base, entry % 4 == 0,
                      let info = x.headers[0x3ff], UInt64(info)+8 <= UInt64(x.executableOffset) else {
                    throw CompileFailure("Нет корректных адресов или описания формата XEX.")
                }
                log += String(format:"Entry %08X • Base %08X\n",entry,base)
                let format = try read(UInt64(info),8)
                let encryption = Int(format[4])*256 + Int(format[5])
                let compression = Int(format[6])*256 + Int(format[7])
                let types = [0:"нет",1:"Basic",2:"LZX",3:"Delta"]
                let label = types[compression] ?? String(compression)
                log += "Шифрование: \(encryption == 0 ? "нет" : "да") • сжатие: \(label)\n"
                guard encryption == 0 else { throw CompileFailure("Зашифрованный XEX. Анализ заголовков завершён, код не загружен.") }
                let pe = UInt64(x.executableOffset)
                guard base % 4 == 0 else { throw XEXError.malformed }
                let entryRVA = UInt64(entry-base)
                // Include helpers placed before the entry point as well as after it.
                let rva = entryRVA - min(65536,entryRVA)
                let windowEnd = entryRVA + 65536
                codeBase = base + UInt32(rva)
                startPC = entry
                if compression == 0 {
                    guard try read(pe,2) == Data("MZ".utf8) else { throw CompileFailure("Нет сигнатуры MZ") }
                    let start = pe + rva
                    guard pe + entryRVA < size else { throw XEXError.malformed }
                    input = try read(start,Int(min(windowEnd-rva,size-start)) & ~3)
                } else if compression == 1 {
                    // Read only the entry window of a sparse image. Do not
                    // allocate the entire virtual image or its zero runs.
                    let length = Int(u32(format,0))
                    guard length >= 16, length <= 524296, length % 8 == 0 else { throw XEXError.malformed }
                    let table = try header(info,length)
                    var disk = pe, va: UInt64 = 0
                    var window = Data(count:Int(windowEnd-rva))
                    for i in stride(from:8,to:length,by:8) {
                        let n = UInt64(u32(table,i)), zero = UInt64(u32(table,i+4))
                        guard disk+n <= size, va+n+zero <= 0x100000000 else { throw XEXError.malformed }
                        if i == 8 {
                            guard n >= 2, try read(pe,2) == Data("MZ".utf8) else { throw XEXError.malformed }
                        }
                        let low = max(va,rva), high = min(va+n,windowEnd)
                        if high > low {
                            let fragment = try read(disk+(low-va),Int(high-low))
                            window.replaceSubrange(Int(low-rva)..<Int(high-rva),with:fragment)
                        }
                        va += n+zero
                        disk += n
                    }
                    guard entryRVA < va else { throw XEXError.malformed }
                    input = window.prefix(Int(min(windowEnd-rva,va-rva)) & ~3)
                } else { throw CompileFailure("Сжатие \(label) пока не поддерживается.") }
            }
            return try package(input,log:log,base:codeBase,entry:startPC)
        } catch is XEXError { return ForgeResult(log:log+"Некорректный XEX2 или границы файла.") }
        catch { return ForgeResult(log:log+error.localizedDescription) }
    }
}
