import XCTest

final class PeopleTests: XCTestCase {
    @MainActor
    func testCancelContactRemovalAndClearOnlyHistory() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        func find(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func tap(_ id: String) {
            let item = find(id)
            XCTAssertTrue(item.waitForExistence(timeout: 12), id)
            item.tap()
        }
        tap("enterDemo")
        tap("thread.ines")
        tap("people.details")
        XCTAssertTrue(find("people.done").waitForExistence(timeout: 10))
        let removal = find("people.remove")
        for _ in 0..<4 {
            if removal.exists && removal.isHittable { break }
            app.swipeUp()
        }
        tap("people.remove")
        let cancel = app.alerts.buttons["Cancelar"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 6))
        cancel.tap()
        tap("people.clear")
        let clear = app.alerts.buttons["Limpar"].firstMatch
        XCTAssertTrue(clear.waitForExistence(timeout: 6))
        clear.tap()
        XCTAssertTrue(find("thread.tiago").waitForExistence(timeout: 12))
        XCTAssertFalse(find("thread.ines").exists)
        if app.tabBars.buttons["Contactos"].exists {
            app.tabBars.buttons["Contactos"].tap()
        } else {
            tap("xauxat.tab.contacts")
        }
        tap("thread.ines")
        XCTAssertTrue(app.textFields["composer"].waitForExistence(timeout: 8))
        XCTAssertFalse(find("message.bubble").exists)
    }

    @MainActor
    func testPrivateInvite() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        func tap(_ id: String) {
            let item = app.descendants(matching: .any).matching(identifier: id).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 15), id)
            item.tap()
        }

        tap("enterDemo")
        tap("Nova conversa")
        tap("people.privateQR")
        tap("people.makeInvite")
        XCTAssertTrue(app.staticTexts["0 de 1 utilizações"].waitForExistence(timeout: 12))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Convite local"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
