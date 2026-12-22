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
        tab("contacts", "Contactos", destination: app.staticTexts["Sem contactos"])
        tab("settings", "Definições", destination: app.buttons["settings.lock"])
        tap("settings.lock")
        unlock()
        XCTAssertTrue(app.staticTexts["Sem conversas"].waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        unlock()
        XCTAssertTrue(app.staticTexts["Sem conversas"].waitForExistence(timeout: 10))
        #if targetEnvironment(simulator) && XAU_QR_TEST
        // Only CI's disposable simulator has a known first photo. Use the
        // actual system picker and stop before sending a contact request.
        tap("Ler código QR")
        tap("invite.photo")
        let photo = app.images.matching(NSPredicate(
            format: "label BEGINSWITH[c] 'Photo,' OR label BEGINSWITH[c] 'Foto,' OR label BEGINSWITH[c] 'Fotografia,'"
        )).firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 40))
        // PHPicker exposes its remote grid thumbnails as AX images, but
        // the containing grid handles touches. Tap the visible thumbnail's
        // centre using the app, without hard-coding a device or grid layout.
        let frame = photo.frame
        let viewport = app.frame
        XCTAssertGreaterThan(frame.width, 0)
        XCTAssertGreaterThan(frame.height, 0)
        XCTAssertTrue(viewport.contains(frame))
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.midX - viewport.minX, dy: frame.midY - viewport.minY))
            .tap()
        XCTAssertTrue(app.buttons["contact.confirm"].waitForExistence(timeout: 40))
        XCTAssertEqual(app.state, .runningForeground)
        let confirmation = XCTAttachment(screenshot: app.screenshot())
        confirmation.name = "QR-import-confirmation"
        confirmation.lifetime = .keepAlways
        add(confirmation)
        tap("Ler outro código QR")
        XCTAssertTrue(app.buttons["invite.photo"].waitForExistence(timeout: 10))
        tap("Fechar")
        XCTAssertTrue(app.staticTexts["Sem conversas"].waitForExistence(timeout: 10))
        #endif
    }
}
