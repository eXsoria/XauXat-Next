import XCTest

extension XCUIApplication {
    @MainActor
    func launchInPortuguese() {
        launchArguments += ["-AppleLanguages", "(pt-PT)", "-AppleLocale", "pt_PT"]
        launch()
    }
}

final class LocalizationTests: XCTestCase {
    @MainActor
    func testEnglishAndPortugueseConversationActions() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let examples = [("en", "en_US", "Chats", "Hide", "Lock"),
                        ("pt-PT", "pt_PT", "Conversas", "Arquivar", "Trancar")]
        for (language, locale, chats, archive, lock) in examples {
            app.launchArguments = ["-AppleLanguages", "(\(language))", "-AppleLocale", locale]
            app.launch()
            let enter = app.buttons["enterDemo"]
            XCTAssertTrue(enter.waitForExistence(timeout: 15))
            enter.tap()
            XCTAssertTrue(app.staticTexts[chats].waitForExistence(timeout: 10))
            let row = app.buttons["thread.ines"]
            XCTAssertTrue(row.waitForExistence(timeout: 8))
            row.swipeLeft()
            for (key, title) in [("archive", archive), ("lock", lock)] {
                let button = app.buttons["xauxat.chatAction.\(key).ines"]
                XCTAssertTrue(button.waitForExistence(timeout: 6))
                XCTAssertTrue(button.label.contains(title), "\(button.label) in \(language)")
            }
            app.terminate()
        }
    }
}
