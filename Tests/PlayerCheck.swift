#if targetEnvironment(simulator) && FORGE_PLAY
import Foundation
import UIKit
import UniformTypeIdentifiers

@MainActor func testPlayer(_ library:GameLibrary) async {
    let traceFile = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0]
        .appendingPathComponent("picker-steps.txt")
    var steps = ""
    func trace(_ step: String) {
        steps += "\(step) | choose=\(library.canChoose) busy=\(library.busy) count=\(library.catalog.count) error=\(library.error ?? "-")\n"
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
    // Present the real system controller from the SwiftUI sheet. Files runs
    // out of process, so supply test URLs through the controller's delegate.
    func pick(_ mode: XboxPickerMode, _ file: URL?) async {
        await waitIdle()
        trace("opening " + mode.rawValue + " " + (file?.lastPathComponent ?? "cancel"))
        library.choose(mode)
        precondition(library.picker == mode)
        for _ in 0..<200 {
            if let picker = XboxFileBrowser.visiblePicker,
               picker.viewIfLoaded?.window != nil, !picker.isBeingDismissed,
               let handler = picker.delegate as? XboxFileBrowser.Coordinator, handler.mode == mode {
                trace("visible " + mode.rawValue)
                // Wait for the system's presentation transition before
                // exercising the same delegate callbacks that Files uses.
                try? await Task.sleep(nanoseconds:1_200_000_000)
                precondition(!picker.allowsMultipleSelection)
                if let file {
                    handler.documentPicker(picker,didPickDocumentsAt:[file])
                } else {
                    handler.documentPickerWasCancelled(picker)
                }
                trace("delegate returned")
                await waitIdle()
                trace("dismissed " + mode.rawValue)
                for _ in 0..<40 {
                    if picker.viewIfLoaded?.window == nil { break }
                    try? await Task.sleep(nanoseconds:50_000_000)
                }
                precondition(picker.viewIfLoaded?.window == nil)
                try? await Task.sleep(nanoseconds:350_000_000)
                return
            }
            try? await Task.sleep(nanoseconds:50_000_000)
        }
        trace("no picker, created=\(XboxFileBrowser.visiblePicker != nil), attached=\(XboxFileBrowser.visiblePicker?.viewIfLoaded?.window != nil)")
        fatalError("Picker did not appear: " + mode.rawValue)
    }
    await waitIdle()
    precondition(library.log.contains { $0.hasPrefix("Metal") })
    precondition(XboxPickerMode.gameFolder.types == [.folder])
    precondition(XboxPickerMode.gameFile.types.contains(.item))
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
    precondition(library.catalog.first?.name == "Диск 1")
    await pick(.gameFile,nil)
    precondition(library.error == nil)

    guard let game = library.catalog.first else { fatalError("missing import") }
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
    precondition(library.error?.contains("папку игры целиком") == true)
    precondition(library.catalog.first?.name == "Диск 1")
    precondition(!UIApplication.shared.isIdleTimerDisabled)
    try! Data("PASS system file and folder picker presentation, delegate cancellation, ISO copy, nested folder and assets, standalone default.xex rejection, two start/stop cycles, 7777 Pulse cases".utf8)
        .write(to:docs.appendingPathComponent("play.txt"),options:.atomic)
}
#endif
