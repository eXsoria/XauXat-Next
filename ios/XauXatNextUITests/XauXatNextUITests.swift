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
        func tab(_ id: String, _ label: String, destination: XCUIElement) {
            let item = app.tabBars.buttons[label].firstMatch
            if item.exists { item.tap() }
            else { tap("xauxat.tab.\(id)") }
            // Verify the visible destination instead of relying on the glass
            // tab bar's transient selected trait or sending a second tap.
            XCTAssertTrue(destination.waitForExistence(timeout: 25), label)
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
        XCTAssertTrue(app.staticTexts["Ainda não tens conversas."].waitForExistence(timeout: 12))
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
        // Present the real system photo picker twice, without granting
        // library access or depending on any images in the simulator.
        for _ in 0..<2 {
            tap("invite.photo")
            let cancel = app.buttons.matching(NSPredicate(
                format: "label IN %@", ["Cancel", "Cancelar", "Close"]
            )).firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 35))
            cancel.tap()
            // The picker is a remote view. Wait for it to leave the
            // accessibility hierarchy before querying the presenting sheet.
            if #available(iOS 18.0, *) {
                XCTAssertTrue(cancel.waitForNonExistence(timeout: 35))
            } else {
                let closed = XCTNSPredicateExpectation(
                    predicate: NSPredicate(format: "exists == false"), object: cancel
                )
                wait(for: [closed], timeout: 35)
            }
            let reader = app.buttons["invite.photo"].firstMatch
            XCTAssertTrue(reader.waitForExistence(timeout: 35))
            XCTAssertTrue(reader.isEnabled)
            XCTAssertTrue(reader.isHittable)
            XCTAssertEqual(app.state, .runningForeground)
        }
        tap("Fechar")
        tab("contacts", "Contactos", destination: app.staticTexts["Ainda não tens contactos."])
        tab("settings", "Definições", destination: app.buttons["settings.lock"])
        tap("settings.lock")
        unlock()
        XCTAssertTrue(app.staticTexts["Ainda não tens conversas."].waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        unlock()
        XCTAssertTrue(app.staticTexts["Ainda não tens conversas."].waitForExistence(timeout: 10))
    }
}
