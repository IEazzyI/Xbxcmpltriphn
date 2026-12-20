#if targetEnvironment(simulator) && FORGE_PLAY
import Foundation
import UIKit

@MainActor func testPlayer(_ library:GameLibrary) async {
    func waitIdle() async {
        for _ in 0..<200 {
            if library.ready && !library.busy { return }
            try? await Task.sleep(nanoseconds:50_000_000)
        }
        fatalError("Player stalled: " + (library.error ?? library.state))
    }
    await waitIdle()
    precondition(library.log.contains { $0.hasPrefix("Metal") })
    let dir = FileManager.default.temporaryDirectory
    let bad = dir.appendingPathComponent("default.xex")
    try! Data("fixture".utf8).write(to:bad)
    library.add(bad)
    await waitIdle()
    precondition(library.catalog.isEmpty && library.error != nil)
    library.error = nil
    let sample = dir.appendingPathComponent("Contract.iso")
    try! Data("fixture".utf8).write(to:sample)
    library.add(sample)
    await waitIdle()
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
    let docs = FileManager.default.urls(for:.documentDirectory,in:.userDomainMask)[0]
    try! Data("PASS simulator adapter, import validation, settings, two start/stop cycles and 7777 interpreted vs native Pulse cases".utf8)
        .write(to:docs.appendingPathComponent("play.txt"),options:.atomic)
}
#endif
