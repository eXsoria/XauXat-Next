import XCTest

final class MessageTests: XCTestCase {
    @MainActor
    func testUnconfiguredInviteStaysOffline() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        func item(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        let entry = item("paired.open")
        XCTAssertTrue(entry.waitForExistence(timeout: 12))
        entry.tap()
        XCTAssertTrue(item("paired.disabled").waitForExistence(timeout: 8))
        for identifier in ["paired.consent", "paired.age", "paired.route", "paired.invite", "paired.join"] {
            XCTAssertFalse(item(identifier).exists)
        }
        app.navigationBars.buttons["Fechar"].tap()
        XCTAssertTrue(entry.waitForExistence(timeout: 8))
    }

    @MainActor
    func testDraftAndHistory() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        func tap(_ id: String) {
            let item = app.descendants(matching: .any).matching(identifier: id).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 12), id)
            item.tap()
        }
        let editor = app.textFields["composer"]
        tap("enterDemo")
        tap("thread.ines")
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        editor.tap()
        editor.typeText("Rascunho")
        app.navigationBars.buttons.firstMatch.tap()
        tap("thread.tiago")
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        XCTAssertNotEqual(editor.value as? String, "Rascunho")
        app.navigationBars.buttons.firstMatch.tap()
        tap("thread.ines")
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        XCTAssertEqual(editor.value as? String, "Rascunho")
        tap("composer.send")
        let sent = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "message.bubble", "Rascunho"))
            .firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 8))
        tap("message.options")
        let search = app.buttons["Pesquisar"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 8))
        search.tap()
        let field = app.textFields["message.search"]
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("farol")
        XCTAssertTrue(app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "message.bubble", "farol"))
            .firstMatch.waitForExistence(timeout: 6))
        XCTAssertFalse(sent.exists)
    }
}
