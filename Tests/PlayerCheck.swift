#if targetEnvironment(simulator) && FORGE_PLAY
import Foundation
import UIKit
import UniformTypeIdentifiers

@MainActor func testPlayer(_ library:GameLibrary, _ engine:XFEngine) async {
    let traceFile = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0]
        .appendingPathComponent("picker-steps.txt")
    var steps = ""
    func trace(_ step: String) {
        steps += "\(step) | choose=\(library.canChoose) busy=\(library.busy) count=\(library.catalog.count) error=\(library.error ?? "-") note=\(library.importNote ?? "-")\n"
        try? steps.write(to:traceFile, atomically:true, encoding:.utf8)
    }
    trace("launch")
    func waitIdle() async {
        for _ in 0..<240 {
            if library.ready && !library.busy && library.canChoose { return }
            try? await Task.sleep(nanoseconds:50_000_000)
        }
        trace("player stalled")
        fatalError("Player stalled: " + (library.error ?? library.state))
    }
    // Exercise both orderings with a real UIKit presentation. The URLs are
    // synthetic, supplied via the controller's delegate, not a Files provider.
    func pick(_ mode: XboxPickerMode, _ file: URL?, late: Bool = true) async {
        await waitIdle()
        trace("opening " + mode.rawValue + " " + (file?.lastPathComponent ?? "cancel"))
        library.choose(mode)
        guard let picker = library.browser.current else { trace("no picker"); fatalError("no picker") }
        for _ in 0..<400 {
            if picker.viewIfLoaded?.window != nil && !picker.isBeingPresented &&
               picker.presentationController?.delegate === library.browser { break }
            try? await Task.sleep(nanoseconds:50_000_000)
        }
        precondition(picker.viewIfLoaded?.window != nil && !picker.allowsMultipleSelection, "Files failed to appear")
        precondition(picker.presentationController?.delegate === library.browser, "Presentation incomplete")
        trace("visible " + mode.rawValue)
        func dismiss() async {
            let presentation = picker.presentationController
            await withCheckedContinuation { (continuation: CheckedContinuation<Void,Never>) in
                picker.dismiss(animated:true) { continuation.resume() }
            }
            if let presentation { library.browser.presentationControllerDidDismiss(presentation) }
            precondition(picker.viewIfLoaded?.window == nil)
        }
        if late { await dismiss(); trace("dismissed before delegate") }
        guard let handler = picker.delegate as? XboxFileBrowser else { fatalError("lost picker delegate") }
        if let file {
            handler.documentPicker(picker,didPickDocumentsAt:[file])
            handler.documentPicker(picker,didPickDocumentsAt:[file])
        } else {
            handler.documentPickerWasCancelled(picker)
        }
        if !late { await dismiss() }
        await waitIdle()
        precondition(library.browser.current == nil)
        trace("completed " + mode.rawValue)
    }
    for _ in 0..<100 {
        if library.browser.anchor?.window != nil { break }
        try? await Task.sleep(nanoseconds:50_000_000)
    }
    await waitIdle()
    precondition(library.log.contains { $0.hasPrefix("Metal") })
    precondition(XboxPickerMode.gameFolder.types == [.folder])
    precondition(XboxPickerMode.gameFile.types.contains(.data))
    precondition(!XboxPickerMode.gameFile.types.contains(.folder))
    let fm = FileManager.default
    let dir = fm.temporaryDirectory
    let docs = fm.urls(for:.documentDirectory,in:.userDomainMask)[0]
    let games = docs.appendingPathComponent("Xbox 360/games",isDirectory:true)
    await pick(.gameFolder,nil)
    precondition(library.catalog.isEmpty && library.error==nil)
    let sample = dir.appendingPathComponent("Контракт 1.ISO")
    var image = Data(count:65536)
    image.append(contentsOf:"MICROSOFT*XBOX*MEDIA".utf8)
    try! image.write(to:sample)
    await pick(.gameFile,sample)
    precondition(library.error == nil, library.error ?? "")
    let saved = games.appendingPathComponent(sample.lastPathComponent)
    let copy = try! Data(contentsOf:saved)
    trace("ISO copied")
    precondition(copy == image && fm.fileExists(atPath:sample.path))
    precondition(library.catalog.first?.name == sample.lastPathComponent)
    precondition(!library.importFailed)
    let discFolder = dir.appendingPathComponent("Диск (Europe, Asia)",isDirectory:true)
    try! fm.createDirectory(at:discFolder,withIntermediateDirectories:true)
    let full = discFolder.appendingPathComponent("Диск (Europe, Asia) (En,Ru).iso")
    let note = discFolder.appendingPathComponent("Notes.txt")
    try! Data(count:263).write(to:note)
    let length: UInt64 = 8_738_846_720
    let signature = Data("MICROSOFT*XBOX*MEDIA".utf8)
    try! Data().write(to:full)
    let handle = try! FileHandle(forWritingTo:full)
    try! handle.truncate(atOffset:length)
    try! handle.seek(toOffset:0x2090000)
    try! handle.write(contentsOf:signature)
    try! handle.close()
    await pick(.gameFolder,discFolder)
    let large = games.appendingPathComponent(full.lastPathComponent)
    precondition(!library.importFailed && library.catalog.contains { $0.name == full.lastPathComponent })
    precondition(!fm.fileExists(atPath:games.appendingPathComponent("Notes.txt").path))
    func checkLarge() {
        let file = try! FileHandle(forReadingFrom:large)
        defer { try? file.close() }
        let size = try! file.seekToEnd()
        precondition(size == length)
        try! file.seek(toOffset:0x2090000)
        let magic = try! file.read(upToCount:20)
        precondition(magic == signature)
    }
    checkLarge()
    trace("sparse 8738846720 byte ISO from folder plus note")
    try! fm.removeItem(at:large)
    library.rescanLocal()
    await waitIdle()
    precondition(library.catalog.count == 1)
    await pick(.gameFile,full,late:false)
    checkLarge()
    precondition(!library.importFailed && library.catalog.count == 2)
    trace("sparse 8738846720 byte ISO as file")
    let inbound = dir.appendingPathComponent("Shared.iso")
    try! image.write(to:inbound)
    library.refresh()
    library.openURL(inbound,using:engine)
    await waitIdle()
    precondition(library.catalog.contains { $0.name == inbound.lastPathComponent })
    trace("open URL during scan")
    let dropped = games.appendingPathComponent("Local.iso")
    try! image.write(to:dropped)
    library.rescanLocal()
    await waitIdle()
    precondition(library.catalog.contains { $0.name == dropped.lastPathComponent })
    trace("local rescan without picker")
    let wrapper = docs.appendingPathComponent("Выбранная папка",isDirectory:true)
    let extracted = wrapper.appendingPathComponent("Диск 1",isDirectory:true)
    try! fm.createDirectory(at:extracted,withIntermediateDirectories:true)
    try! Data("XEX2".utf8).write(to:extracted.appendingPathComponent("DEFAULT.XEX"))
    try! Data("asset".utf8).write(to:extracted.appendingPathComponent("data.bin"))
    await pick(.gameFolder,wrapper)
    precondition(library.error == nil, library.error ?? "")
    let imported = games.appendingPathComponent("Диск 1",isDirectory:true)
    precondition(fm.fileExists(atPath:imported.appendingPathComponent("DEFAULT.XEX").path))
    precondition(fm.fileExists(atPath:imported.appendingPathComponent("data.bin").path))
    precondition(fm.fileExists(atPath:extracted.appendingPathComponent("data.bin").path))
    trace("folder copied")
    precondition(library.catalog.contains { $0.name == "Диск 1" })
    await pick(.gameFile,nil)
    precondition(library.error == nil)

    guard let game = library.catalog.first(where:{ $0.name == "Диск 1" }) else { fatalError("missing import") }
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
    let bad = dir.appendingPathComponent("default.xex")
    try! Data("XEX2".utf8).write(to:bad)
    await pick(.gameFile,bad)
    precondition(library.importFailed && library.importNote?.contains("папку игры целиком") == true)
    precondition(library.catalog.count == 5)
    precondition(!UIApplication.shared.isIdleTimerDisabled)
    try! Data("PASS system file and folder picker presentation, early/late delegate, cancellation, sparse 8.74 GB ISO via both modes, open URL, local games rescan, nested folder and assets, standalone default.xex rejection, two start/stop cycles, 7777 Pulse cases".utf8)
        .write(to:docs.appendingPathComponent("play.txt"),options:.atomic)
}
#endif
