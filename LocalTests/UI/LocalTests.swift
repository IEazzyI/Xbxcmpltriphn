import XCTest

final class LocalTests: XCTestCase {
    @MainActor func testFilesInPlace() throws {
        continueAfterFailure = false
        let player = XCUIApplication(bundleIdentifier:"com.xboxforge.play")
        func requireLabel(_ label: String) throws -> XCUIElement {
            let row = player.descendants(matching:.any)
                .matching(NSPredicate(format:"label BEGINSWITH[c] %@",label)).firstMatch
            guard row.waitForExistence(timeout:20) else {
                print("Local test stopped at \(label)\n\(player.debugDescription.prefix(10000))")
                throw NSError(domain:"Missing: " + label,code:1)
            }
            print("Local PASS \(label)")
            return row
        }
        player.launch()
        _ = try requireLabel("Запустить DirectDisc.iso")
        XCTAssertFalse(player.buttons["choose-game-file"].exists)
        XCTAssertFalse(player.buttons["choose-game-folder"].exists)
        XCTAssertFalse(player.buttons["Запустить FolderDisc.iso"].exists)
        let helper = XCUIApplication()
        helper.launch()
        XCTAssertTrue(helper.staticTexts["Transfer complete"].waitForExistence(timeout:35))
        player.activate()
        _ = try requireLabel("Запустить FolderDisc.iso")
        let refresh = player.buttons["scan-local-games"]
        XCTAssertTrue(refresh.waitForExistence(timeout:10))
        refresh.tap()
        _ = try requireLabel("Запустить DirectDisc.iso")
        try requireLabel("Компилятор").tap()
        try requireLabel("Файлы XboxForge").tap()
        _ = try requireLabel("TestFolder/FolderDisc.iso")
        player.terminate()
        player.launch()
        _ = try requireLabel("Запустить FolderDisc.iso")
    }
}
