import XCTest

final class PeopleTests: XCTestCase {
    @MainActor
    func testRejectContactDeletionWhenAppPINMissing() {
        let app = XCUIApplication()
        continueAfterFailure = false
        app.launch()
        openContactDetails(app)
        for action in ["people.clear", "people.remove"] {
            tap(action, in: app)
            let alert = app.alerts["Define um PIN da aplicação"]
            XCTAssertTrue(alert.waitForExistence(timeout: 8))
            alert.buttons["Fechar"].tap()
            XCTAssertFalse(app.buttons["pin.1"].exists)
        }
        tap("people.done", in: app)
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "message.bubble")
            .firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor
    private func tap(_ id: String, in app: XCUIApplication) {
        let item = app.descendants(matching: .any).matching(identifier: id).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 12), id)
        item.tap()
    }

    @MainActor
    private func openContactDetails(_ app: XCUIApplication, configured: Bool = false) {
        if !configured { tap("enterDemo", in: app) }
        tap("thread.ines", in: app)
        tap("people.details", in: app)
        XCTAssertTrue(app.buttons["people.done"].waitForExistence(timeout: 10))
        let removal = app.buttons["people.remove"]
        for _ in 0..<4 {
            if removal.exists && removal.isHittable { break }
            app.swipeUp()
        }
    }

    @MainActor
    func testCancelContactRemovalAndClearOnlyHistory() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        func find(_ identifier: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: identifier).firstMatch
        }
        func selectTab(_ name: String, id: String) {
            let tab = app.tabBars.buttons[name]
            if tab.exists { tab.tap() } else { tap("xauxat.tab.\(id)", in: app) }
        }
        func enterExamplePIN() {
            for (index, digit) in [3, 1, 4, 1, 5, 9].enumerated() {
                let before = app.otherElements["PIN, \(index) de 6 dígitos"]
                XCTAssertTrue(before.waitForExistence(timeout: 10))
                let key = app.buttons["pin.\(digit)"]
                XCTAssertTrue(key.waitForExistence(timeout: 10))
                XCTAssertTrue(key.isHittable)
                key.tap()
                // Under load a synthesized tap can leave the counter unchanged.
                // Retry only that tap, and only while the same count is visible.
                let changed = NSPredicate(format: "exists == false")
                let advance = XCTNSPredicateExpectation(predicate: changed, object: before)
                if XCTWaiter.wait(for: [advance], timeout: 5) == .timedOut,
                   before.exists, key.isHittable {
                    key.tap()
                }
            }
        }
        tap("enterDemo", in: app)
        XCTAssertTrue(find("thread.ines").waitForExistence(timeout: 12))
        selectTab("Definições", id: "settings")
        tap("Privacidade e segurança", in: app)
        tap("Bloqueio da aplicação", in: app)
        enterExamplePIN()
        XCTAssertTrue(app.staticTexts["Confirma o PIN"].waitForExistence(timeout: 10))
        enterExamplePIN()
        XCTAssertTrue(find("Alterar PIN da aplicação").waitForExistence(timeout: 10))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(find("Privacidade e segurança").waitForExistence(timeout: 10))
        selectTab("Conversas", id: "chats")
        openContactDetails(app, configured: true)
        tap("people.remove", in: app)
        let cancel = app.alerts.buttons["Cancelar"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 6))
        cancel.tap()
        tap("people.clear", in: app)
        let clear = app.alerts.buttons["Limpar"].firstMatch
        XCTAssertTrue(clear.waitForExistence(timeout: 6))
        clear.tap()
        XCTAssertTrue(app.staticTexts["Confirmar eliminação"].waitForExistence(timeout: 12))
        enterExamplePIN()
        XCTAssertTrue(find("thread.tiago").waitForExistence(timeout: 12))
        XCTAssertFalse(find("thread.ines").exists)
        selectTab("Contactos", id: "contacts")
        tap("thread.ines", in: app)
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
