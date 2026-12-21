#if targetEnvironment(simulator) && FORGE_PLAY
import Foundation
import UIKit

@MainActor func testPlayer(_ library:GameLibrary, _ engine:XFEngine) async {
    let fm = FileManager.default
    let docs = LocalFiles.documents
    let traceFile = docs.appendingPathComponent("library-steps.txt")
    var steps = ""
    func trace(_ step: String) {
        steps += "\(step) | busy=\(library.busy) count=\(library.catalog.count) error=\(library.error ?? "-")\n"
        try? steps.write(to:traceFile, atomically:true, encoding:.utf8)
    }
    func waitIdle() async {
        for _ in 0..<240 {
            if library.ready && !library.busy { return }
            try? await Task.sleep(nanoseconds:50_000_000)
        }
        trace("player stalled")
        fatalError(library.error ?? library.state)
    }
    trace("launch")
    await waitIdle()
    precondition(library.log.contains { $0.hasPrefix("Metal") })
    precondition(library.log.contains("VMX и VMX128 • тест пройден"))
    trace("VMX merge and VMX128 unpack passed")
    precondition(library.log.contains("STWX • тест записи пройден"))
    trace("STWX and big-endian readback passed")
    let summary = "PowerPC • Запись 4 Б • 00000000\nИгра не обработала исключение\nPC 8384C6D0 • 7D2A592E"
    let report = summary + "\n\n" + String(repeating:"8384C6CC 39600000 00000055 00000000 00000000\n",count:32)
    precondition(GameLibrary.summary(report)==summary && GameLibrary.summary(summary)==summary)
    engine.event?("log",report)
    engine.event?("error",report)
    precondition(library.error==report && library.log.last==report && library.log.filter { $0==report }.count==1)
    precondition(library.lastReport?.hasSuffix(report)==true)
    precondition(GameLibrary().lastReport==library.lastReport)
    UserDefaults.standard.removeObject(forKey:"XboxForge.Play.powerPCReport")
    library.error=nil
    trace("Full fault report retained across launch, compact alert")
    let info = Bundle.main.infoDictionary!
    precondition(info["UIFileSharingEnabled"] as? Bool == true)
    precondition(info["LSSupportsOpeningDocumentsInPlace"] as? Bool == true)
    precondition(info["CFBundleDocumentTypes"] == nil)
    let sample = docs.appendingPathComponent("Startup.ISO")
    precondition(library.catalog.map(\.id) == [sample.path])
    trace("root ISO found at startup")
    let wrapper = docs.appendingPathComponent("Диск (Europe, Asia)",isDirectory:true)
    let extracted = wrapper.appendingPathComponent("Диск 1",isDirectory:true)
    let old = docs.appendingPathComponent("Xbox 360/games",isDirectory:true)
    let partial = docs.appendingPathComponent("pending.part",isDirectory:true)
    let trash = docs.appendingPathComponent(".Trash/removed",isDirectory:true)
    for path in [extracted,old,partial,trash] { try! fm.createDirectory(at:path,withIntermediateDirectories:true) }
    let xex = extracted.appendingPathComponent("DEFAULT.XEX")
    let legacy = old.appendingPathComponent("Legacy.iso")
    let asset = extracted.appendingPathComponent("data.bin")
    let compiler = wrapper.appendingPathComponent("Run.ppc")
    try! Data("XEX2".utf8).write(to:xex)
    try! Data("asset".utf8).write(to:asset)
    try! Cartridge.sum.write(to:compiler)
    try! Data(count:263).write(to:wrapper.appendingPathComponent("Notes.txt"))
    for target in [legacy,partial.appendingPathComponent("Pending.iso"),
                   trash.appendingPathComponent("Removed.iso"),docs.appendingPathComponent(".Hidden.iso")] {
        try! Data(contentsOf:sample).write(to:target)
    }
    let full = wrapper.appendingPathComponent("Диск (Europe, Asia) (En,Ru).iso")
    let length: UInt64 = 8_738_846_720
    let signature = Data("MICROSOFT*XBOX*MEDIA".utf8)
    try! Data().write(to:full)
    let writer = try! FileHandle(forWritingTo:full)
    try! writer.truncate(atOffset:length)
    try! writer.seek(toOffset:0x2090000)
    try! writer.write(contentsOf:signature)
    try! writer.close()
    let inode = try! fm.attributesOfItem(atPath:full.path)[.systemFileNumber] as! NSNumber
    library.rescan()
    library.rescan()
    await waitIdle()
    let expected = Set([sample,full,xex,legacy].map(\.path))
    precondition(Set(library.catalog.map(\.id)) == expected && library.catalog.count == 4)
    let local = try! LocalFiles.list()
    precondition(Set(local.filter(LocalFiles.isGame).map(\.path)) == expected)
    precondition(local.contains(compiler))
    precondition(!fm.fileExists(atPath:old.appendingPathComponent(full.lastPathComponent).path))
    precondition(library.catalog.contains { $0.relativePath == "Диск (Europe, Asia)/Диск 1/DEFAULT.XEX" })
    trace("root, sparse 8738846720 byte ISO, extracted folder, compiler files and legacy library")
    guard let image = library.catalog.first(where:{ $0.id == full.path }),
          let game = library.catalog.first(where:{ $0.id == xex.path }) else { fatalError("missing game") }
    library.play(image)
    precondition(library.running && library.canStop)
    library.quit()
    await waitIdle()
    let reader = try! FileHandle(forReadingFrom:full)
    let size = try! reader.seekToEnd()
    try! reader.seek(toOffset:0x2090000)
    let magic = try! reader.read(upToCount:20)
    try! reader.close()
    let after = try! fm.attributesOfItem(atPath:full.path)[.systemFileNumber] as! NSNumber
    precondition(size == length && magic == signature && after == inode)
    trace("launched at original path and preserved file identity")
    let renamed = docs.appendingPathComponent("New name.iso")
    try! fm.moveItem(at:sample,to:renamed)
    precondition(!engine.start(sample.path))
    library.rescan()
    await waitIdle()
    precondition(library.catalog.contains { $0.id == renamed.path })
    try! fm.removeItem(at:renamed)
    library.rescan()
    await waitIdle()
    precondition(library.catalog.count == 3 && !engine.start(renamed.path))
    trace("rescan dropped removed file, no stale launch")
    precondition(game.count==2 && game.titleID=="00000001" && !library.running)
    library.settings()
    await waitIdle()
    library.settings(game)
    await waitIdle()
    for _ in 0...1 {
        library.play(game)
        precondition(library.canStop && library.running && library.disabled)
        precondition(UserDefaults.standard.string(forKey:"XboxForge.Play.lastAttempt") != nil)
        library.play(game)
        library.quit()
        await waitIdle()
    }
    precondition(library.error==nil && !library.running)
    precondition(UserDefaults.standard.string(forKey:"XboxForge.Play.lastAttempt") == nil)
    var regs = [UInt64](repeating:0,count:32)
    regs[3]=55; regs[4]=55; regs[8]=3
    var ram = [UInt8](repeating:0,count:65536)
    precondition(forge_entry(&regs,&ram)==0 && regs[5]==1 && regs[8]==3)
    precondition(library.log.contains { $0.contains("тест стека и вызовов пройден") })
    for p in 0...100 {
        for t in 12...88 {
            var native = [UInt64](repeating:0,count:32)
            native[3]=UInt64(p); native[4]=UInt64(t); native[6]=3; native[8]=2
            var interpreted = native
            precondition(forge_entry(&native,&ram)==0)
            precondition(runLocalPowerPC(Cartridge.pulse,&interpreted)==0)
            precondition(native == interpreted)
        }
    }
    trace("Pulse passed")
    // Supply a small, uncompressed synthetic XEX2 through both input paths.
    var module = Data(count:0x11000)
    func word(_ offset: Int, _ value: UInt32) {
        withUnsafeBytes(of:value.bigEndian) { module.replaceSubrange(offset..<(offset+4),with:$0) }
    }
    word(0,0x58455832); word(8,0x1000); word(16,0x100); word(20,3)
    word(24,0x10100); word(28,0x82000000)
    word(32,0x10201); word(36,0x82000000)
    word(40,0x40006); word(44,0x60)
    word(0x60,0x003b8d49); word(0x6c,0x5553088c)
    word(0x104,65536); word(0x210,0x82000000); word(0x280,1); word(0x284,0x11)
    word(0x1000,0x38600037); word(0x1004,0x4e800020)
    try! module.write(to:xex)
    let edit = try! FileHandle(forWritingTo:full)
    try! edit.seek(toOffset:0x2090014)
    try! edit.write(contentsOf:Data([34,0,0,0,0,8,0,0]))
    try! edit.seek(toOffset:0x2080000+34*2048)
    try! edit.write(contentsOf:Data([0,0,0,0,36,0,0,0,0,16,1,0,0,11])+Data("DeFAult.xeX".utf8))
    try! edit.seek(toOffset:0x2080000+36*2048)
    try! edit.write(contentsOf:module)
    try! edit.close()
    for url in [xex,full] {
        let result = try! await Task.detached { try ForgeGame.build(url) }.value
        guard let ipa = result.ipa, fm.fileExists(atPath:ipa.path),
              result.log.contains("подсказки отключены"),result.log.contains("1 блоков, 2 команд") else {
            fatalError(result.log)
        }
        if url == xex { try! fm.removeItem(at:ipa) }
    }
    trace("PASS XEX and ISO to ARM64 IPA, exact-disc profile verification")

    let saved = try! Data(contentsOf:asset)
    precondition(saved == Data("asset".utf8))
    precondition((try! fm.contentsOfDirectory(atPath:old.path)) == ["Legacy.iso"])
    try! Data("PASS local startup, 8.74 GB sparse ISO, recursive scan, old games, original files, rename and removal, compiler, 7777 Pulse cases".utf8)
        .write(to:docs.appendingPathComponent("play.txt"),options:.atomic)
}
#endif
