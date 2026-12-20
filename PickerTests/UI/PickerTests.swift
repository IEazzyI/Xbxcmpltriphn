import XCTest

final class PickerTests: XCTestCase {
    @MainActor func testFileAndFolderFromAnotherApp() throws {
        continueAfterFailure = false
        let source = XCUIApplication()
        source.launch()
        XCTAssertTrue(source.staticTexts["Ready for Files"].waitForExistence(timeout:15))
        let player = XCUIApplication(bundleIdentifier:"com.xboxforge.play")
        player.launch()

        func named(_ name: String) -> XCUIElement {
            player.descendants(matching:.any)
                .matching(NSPredicate(format:"label BEGINSWITH[c] %@",name)).firstMatch
        }
        func tap(_ element: XCUIElement, _ stage: String) throws {
            guard element.waitForExistence(timeout:15) else {
                print("Picker stopped at \(stage)\n\(player.debugDescription.prefix(12000))")
                throw NSError(domain:"Missing control: " + stage,code:1)
            }
            element.tap()
            print("Picker tapped \(stage)")
        }
        func reachSource(_ child: String) throws {
            if named(child).waitForExistence(timeout:3) { return }
            if !named("PickerSource").exists {
                if !named("On My iPhone").exists {
                    let browse = player.tabBars.buttons["Browse"].firstMatch
                    try tap(browse,"Browse")
                    if !named("On My iPhone").waitForExistence(timeout:2) && !named("PickerSource").exists {
                        try tap(browse,"Browse root")
                    }
                }
                if !named("PickerSource").exists {
                    try tap(named("On My iPhone"),"On My iPhone")
                }
            }
            try tap(named("PickerSource"),"PickerSource")
        }
        func checkImported(_ name: String) throws {
            let row = named("Запустить " + name)
            guard row.waitForExistence(timeout:18) else {
                print("Picker did not import \(name)\n\(player.debugDescription.prefix(12000))")
                throw NSError(domain:"Missing game: " + name,code:2)
            }
            print("Picker PASS \(name)")
        }

        try tap(player.buttons["choose-game-file"],"file chooser")
        try reachSource("DirectDisc")
        try tap(named("DirectDisc"),"DirectDisc.iso")
        if player.buttons["Open"].waitForExistence(timeout:1) { try tap(player.buttons["Open"],"confirm file") }
        try checkImported("DirectDisc.iso")

        try tap(player.buttons["choose-game-folder"],"folder chooser")
        try reachSource("TestFolder")
        try tap(named("TestFolder"),"TestFolder")
        try tap(player.buttons["Open"],"confirm folder")
        try checkImported("FolderDisc.iso")
    }
}
