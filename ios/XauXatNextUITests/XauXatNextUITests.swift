import XCTest

final class XauXatNextUITests: XCTestCase {
    @MainActor
    func testNativeEntryAndLock() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let pin = "826471"
        func tap(_ id: String) {
            let item = app.buttons[id].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 12), id)
            item.tap()
        }
        func tab(_ id: String, _ label: String) {
            let item = app.tabBars.buttons[label]
            guard item.exists else { tap("xauxat.tab.\(id)"); return }
            // On a busy simulator the glass tab bar can still be settling after
            // the previous transition. Verify the destination before proceeding.
            let selected = NSPredicate(format: "selected == true")
            for attempt in 1...2 {
                item.tap()
                let ready = XCTNSPredicateExpectation(predicate: selected, object: item)
                if XCTWaiter.wait(for: [ready], timeout: 10) == .completed { return }
                if attempt == 2 { XCTFail("Não foi possível abrir o separador \(label)") }
            }
        }
        func enterPIN(_ id: String) {
            let field = app.secureTextFields[id].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 10), id)
            field.tap()
            field.typeText(pin)
        }
        func unlock() {
            enterPIN("profile.pin")
            tap("profile.unlock")
        }
        app.launch()
        if app.buttons["onboarding.start"].waitForExistence(timeout: 6) {
            tap("onboarding.start")
            let field = app.textFields["onboarding.name"]
            XCTAssertTrue(field.waitForExistence(timeout: 8))
            field.tap()
            field.typeText("Lima")
            tap("onboarding.continue")
            enterPIN("onboarding.pin")
            tap("onboarding.pinContinue")
            tap("onboarding.off")
            tap("onboarding.finish")
        } else {
            unlock()
        }
        XCTAssertTrue(app.staticTexts["Sem conversas"].waitForExistence(timeout: 12))
        XCTAssertFalse(app.staticTexts["Demonstração local"].exists)
        XCTAssertTrue(app.buttons["Ler código QR"].exists)
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Conversas"
        shot.lifetime = .keepAlways
        add(shot)
        tap("Nova conversa")
        XCTAssertTrue(app.buttons["contact.scan"].waitForExistence(timeout: 8))
        tap("contact.scan")
        XCTAssertTrue(app.buttons["invite.paste"].waitForExistence(timeout: 8))
        tap("Fechar")
        tab("contacts", "Contactos")
        XCTAssertTrue(app.staticTexts["Sem contactos"].waitForExistence(timeout: 6))
        tab("settings", "Definições")
        tap("settings.lock")
        unlock()
        XCTAssertTrue(app.staticTexts["Sem conversas"].waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        unlock()
        XCTAssertTrue(app.staticTexts["Sem conversas"].waitForExistence(timeout: 10))
    }
}
