import Foundation

enum Cartridge {
    // r3 cursor, r4 target, r5 points, r6 streak, r7 hit flag, r8 lives.
    // subf r9,r4,r3 ; addi r9,r9,9 ; cmplwi r9,18 ; bgt miss
    // A wrapping unsigned comparison also rejects negative distances below -9.
    static let pulse: Data = {
        let words: [UInt32] = [
            0x7d241850, 0x39290009, 0x28090012, 0x41810014,
            0x38c60001, 0x7ca53214, 0x38e00001, 0x4e800020,
            0x38c00000, 0x38e00000, 0x3908ffff, 0x4e800020
        ]
        return AOT.encode(words)
    }()

    // r3 += 10+9+...+1. The caller saves LR in a stack frame and the
    // helper uses CTR. The word at 0x20 demonstrates big-endian storage.
    static let sum = AOT.encode([
        0x7c0802a6, 0x9421ffe0, 0xf8010010, 0x48000019,
        0xe8010010, 0x38210020, 0x7c0803a6, 0x90600020,
        0x4e800020, 0x3880000a, 0x7c8903a6, 0x7c632214,
        0x3884ffff, 0x4200fff8, 0x4e800020
    ])

    // The reserved section belongs to the project's unsigned runner at build
    // time. Only compiler-generated instructions may enter this section.
    private static func link(template: Data, product: Native.Product) throws -> Data {
        let code = product.binary
        guard code.count <= 262144 else { throw CompileFailure("Код не помещается в 256 КиБ.") }
        let marker = Data([0xc0,0x03,0x5f,0xd6]) + Data("FORGE_SLOT_1".utf8)
        guard let slot = template.range(of:marker), slot.lowerBound % 4 == 0,
              template.count - slot.lowerBound >= 262144,
              template[slot.upperBound..<slot.lowerBound+262144].allSatisfy({$0 == 0}),
              template.range(of:marker,options:[],in:slot.upperBound..<template.count) == nil else {
            throw CompileFailure("Ошибка секции ARM64 в шаблоне приложения.")
        }
        var executable = template
        executable.replaceSubrange(slot.lowerBound..<slot.lowerBound+code.count,with:code)
        return executable
    }

    static func archive(template: Data, product: Native.Product, destination: URL) throws {
        let binary = try link(template:template,product:product)
        let game = product.isPulse
        let name = game ? "Pulse" : "PPC Lab"
        let fields: [String:Any] = [
            "CFBundleIdentifier": game ? "com.xboxforge.pulse" : "com.xboxforge.block",
            "CFBundleExecutable":"ForgeRun", "CFBundleName":name,
            "CFBundleDisplayName":name, "CFBundlePackageType":"APPL",
            "CFBundleVersion":"3","CFBundleShortVersionString":"0.3.0",
            "MinimumOSVersion":"17.0","LSRequiresIPhoneOS":true,
            "UIDeviceFamily":[1,2],"UILaunchScreen":[String:String](),
            "CFBundleSupportedPlatforms":["iPhoneOS"],"ForgePulse":game
        ]
        let plist = try PropertyListSerialization.data(fromPropertyList:fields,format:.binary,options:0)
        var zip = StoredZIP()
        zip.add("Payload/ForgeRun.app/ForgeRun",binary,mode:0o100755)
        zip.add("Payload/ForgeRun.app/Info.plist",plist,mode:0o100644)
        try zip.finish().write(to:destination,options:.atomic)
    }
}

// ZIP32 STORE, restricted to the two small build products above.
private struct StoredZIP {
    private var body = Data(), index = Data()
    private var count: UInt16 = 0
    static let table: [UInt32] = (0..<256).map { n in
        var v = UInt32(n)
        for _ in 0..<8 { v = (v >> 1) ^ (v & 1 == 1 ? 0xedb88320 : 0) }
        return v
    }
    mutating func add(_ path:String, _ data:Data, mode:UInt32) {
        let filename = Data(path.utf8)
        let offset = UInt32(body.count)
        var crc = UInt32.max
        for byte in data { crc = (crc >> 8) ^ Self.table[Int(UInt8(truncatingIfNeeded:crc) ^ byte)] }
        var common = Data()
        for v: UInt16 in [20,0,0,0,0x5821] { common.le(v) }
        common.le(~crc)
        common.le(UInt32(data.count)); common.le(UInt32(data.count))
        common.le(UInt16(filename.count)); common.le(UInt16(0))
        body.le(UInt32(0x04034b50)); body.append(common); body.append(filename); body.append(data)
        index.le(UInt32(0x02014b50)); index.le(UInt16(0x0314)); index.append(common)
        index.le(UInt32(0)); index.le(UInt16(0)); index.le(mode << 16); index.le(offset)
        index.append(filename)
        count += 1
    }
    func finish() -> Data {
        var zip = body + index
        zip.le(UInt32(0x06054b50)); zip.le(UInt32(0)); zip.le(count); zip.le(count)
        zip.le(UInt32(index.count)); zip.le(UInt32(body.count)); zip.le(UInt16(0))
        return zip
    }
}
private extension Data {
    mutating func le<T: FixedWidthInteger>(_ n:T) {
        var v = n.littleEndian
        Swift.withUnsafeBytes(of:&v) { append(contentsOf:$0) }
    }
}
