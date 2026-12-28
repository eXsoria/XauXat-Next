import XCTest

final class XauXatNextUITests: XCTestCase {
    @MainActor
    func testChatGestures() {
        let app = XCUIApplication()
        app.launch()
        func drag(_ element: XCUIElement, _ dx: CGFloat, _ dy: CGFloat = 0) {
            XCTAssertTrue(element.waitForExistence(timeout: 12))
            let frame = element.frame
            let start = app.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: frame.midX, dy: frame.midY))
            start.press(forDuration: 0.12, thenDragTo: start.withOffset(CGVector(dx: dx, dy: dy)),
                        withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        func shot(_ name: String) {
            let item = XCTAttachment(screenshot: app.screenshot())
            item.name = name
            item.lifetime = .keepAlways
            add(item)
        }
        let room = app.buttons["room-2"].firstMatch
        XCTAssertTrue(room.waitForExistence(timeout: 15))
        shot("start")
        let frame = room.frame
        let start = app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: frame.minX + 0.9 * frame.width, dy: frame.midY))
        start.press(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: -0.8 * frame.width, dy: 0)),
                    withVelocity: .slow, thenHoldForDuration: 0.3)
        XCTAssertTrue(app.buttons["Trancar"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["searchShown"].exists)
        XCTAssertFalse(app.staticTexts["opened"].exists)
        shot("swipe")
        let row = app.buttons["room-4"].firstMatch
        let initialY = row.frame.minY
        drag(row, 0, -215)
        shot("scroll")
        XCTAssertLessThan(row.frame.minY, initialY - 135)
        XCTAssertFalse(app.buttons["room-0"].firstMatch.isHittable)
        app.scrollViews.firstMatch.swipeDown()
        XCTAssertTrue(app.staticTexts["searchShown"].waitForExistence(timeout: 6))
        drag(app.staticTexts["reaction"].firstMatch, 92)
        XCTAssertTrue(app.staticTexts["neutral"].exists)
        drag(app.staticTexts["incoming"].firstMatch, 92)
        XCTAssertTrue(app.staticTexts["replyIn"].waitForExistence(timeout: 5))
        drag(app.sliders["seek"].firstMatch, -91)
        XCTAssertTrue(app.staticTexts["replyIn"].exists)
        drag(app.staticTexts["outgoing"].firstMatch, -92)
        XCTAssertTrue(app.staticTexts["replyOut"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["opened"].exists)
        shot("reply")
    }

    @MainActor
    func testNativeEntryAndLock() {
        continueAfterFailure = false
        let app = XCUIApplication()
        let pin = "826471"
        func capture(_ name: String) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = name
            shot.lifetime = .keepAlways
            add(shot)
        }
        func assertTransition(_ succeeded: Bool, _ step: String, line: UInt = #line) {
            if !succeeded { capture(step) }
            XCTAssertTrue(succeeded, step, line: line)
        }
        func waitForDismissal(_ element: XCUIElement, _ step: String, timeout: TimeInterval) {
            if #available(iOS 18.0, *) {
                assertTransition(element.waitForNonExistence(timeout: timeout), step)
            } else {
                let closed = XCTNSPredicateExpectation(
                    predicate: NSPredicate(format: "exists == false"), object: element
                )
                assertTransition(XCTWaiter.wait(for: [closed], timeout: timeout) == .completed, step)
            }
        }
        func waitForInteraction(_ item: XCUIElement, _ id: String) {
            if item.exists && item.isHittable && item.isEnabled { return }
            let ready = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == true AND enabled == true AND hittable == true"),
                object: item
            )
            assertTransition(XCTWaiter.wait(for: [ready], timeout: 12) == .completed, "Interagir com \(id)")
        }
        func tap(_ id: String, requireHittable: Bool = false) {
            let item = app.buttons[id].firstMatch
            assertTransition(item.waitForExistence(timeout: 12), "Encontrar \(id)")
            if requireHittable { waitForInteraction(item, id) }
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
        func enterPIN(_ id: String, candidate: String? = nil) {
            let field = app.secureTextFields[id].firstMatch
            XCTAssertTrue(field.waitForExistence(timeout: 10), id)
            field.tap()
            field.typeText(candidate ?? pin)
        }
        func unlock() {
            enterPIN("profile.pin")
            tap("profile.unlock", requireHittable: true)
        }
        // For an entry that is implemented and enabled on a fresh account:
        // it must be a button the user can press. The screen it opens is
        // not walked here. Entries that are disabled in this state are
        // asserted as disabled where they appear, not with this.
        func checkReady(_ id: String) {
            let item = app.buttons[id].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 10), id)
            waitForInteraction(item, id)
        }
        app.launch()
        if app.buttons["onboarding.start"].waitForExistence(timeout: 6) {
            capture("Boas-vindas")
            // The original has no account transfer on the first screen.
            XCTAssertFalse(app.buttons["onboarding.transfer"].exists)
            tap("onboarding.start")
            let field = app.textFields["onboarding.name"]
            XCTAssertTrue(field.waitForExistence(timeout: 8))
            field.tap()
            field.typeText("Lima")
            tap("onboarding.continue")
            enterPIN("onboarding.pin")
            tap("onboarding.pinContinue")
            XCTAssertTrue(app.buttons["onboarding.off"].waitForExistence(timeout: 8))
            XCTAssertTrue(app.buttons["onboarding.off"].isSelected)
            capture("Notificações")
            tap("onboarding.off")
            tap("onboarding.finish")
        } else {
            unlock()
        }
        XCTAssertTrue(app.staticTexts["Ainda não tens conversas."].waitForExistence(timeout: 12))
        XCTAssertFalse(app.staticTexts["Demonstração local"].exists)
        XCTAssertTrue(app.buttons["Ler código QR"].exists)
        capture("Conversas")
        tap("Nova conversa", requireHittable: true)
        XCTAssertTrue(app.buttons["contact.scan"].waitForExistence(timeout: 8))
        XCTAssertTrue(app.buttons["people.conversation"].exists)
        XCTAssertTrue(app.buttons["people.privateQR"].exists)
        capture("Nova conversa")
        // Group creation is implemented: the row opens its form.
        tap("xauxat.newGroup", requireHittable: true)
        XCTAssertTrue(app.textFields["group.name"].waitForExistence(timeout: 10))
        // What is still missing says so: the group picture has no picker.
        tap("Imagem do grupo")
        let missing = app.alerts["not implemented"]
        XCTAssertTrue(missing.waitForExistence(timeout: 8))
        let accept = missing.buttons["OK"]
        waitForInteraction(accept, "OK")
        accept.tap()
        waitForDismissal(missing, "Fechar o alerta", timeout: 8)
        capture("Criar grupo")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["people.conversation"].waitForExistence(timeout: 8))
        tap("people.conversation")
        XCTAssertTrue(app.buttons["invite.camera"].waitForExistence(timeout: 10))
        capture("Nova conversa sem câmara")
        tap("Fechar")
        tap("Iniciar conversa")
        tap("people.privateQR")
        XCTAssertTrue(app.buttons["invite.expiry"].waitForExistence(timeout: 8))
        capture("Convite")
        tap("invite.info")
        XCTAssertTrue(app.buttons["invite.info.close"].waitForExistence(timeout: 10))
        capture("Ajuda QR")
        tap("invite.info.close")
        tap("Fechar")
        tap("Iniciar conversa")
        tap("contact.scan")
        XCTAssertTrue(app.buttons["invite.paste"].waitForExistence(timeout: 8))
        capture("Leitor")
        // Present the real system photo picker twice, without granting
        // library access or depending on any images in the simulator.
        for _ in 0..<2 {
            tap("invite.photo", requireHittable: true)
            let cancel = app.buttons.matching(NSPredicate(
                format: "label IN %@", ["Cancel", "Cancelar", "Close"]
            )).firstMatch
            XCTAssertTrue(cancel.waitForExistence(timeout: 35))
            // The remote picker can publish Cancel before it accepts taps.
            // Do not advance to the next presentation on existence alone.
            waitForInteraction(cancel, "Cancelar no seletor de fotografias")
            cancel.tap()
            // The picker is a remote view. Wait for it to leave the
            // accessibility hierarchy before querying the presenting sheet.
            waitForDismissal(cancel, "Fechar seletor de fotografias", timeout: 35)
            let reader = app.buttons["invite.photo"].firstMatch
            XCTAssertTrue(reader.waitForExistence(timeout: 35))
            waitForInteraction(reader, "Voltar ao leitor de convites")
            XCTAssertTrue(reader.isEnabled)
            XCTAssertTrue(reader.isHittable)
            XCTAssertEqual(app.state, .runningForeground)
        }
        tap("Fechar")
        tab("groups", "Grupos", destination: app.staticTexts["Ainda não tens grupos."])
        capture("Grupos")
        tap("Novo grupo ou convite")
        XCTAssertTrue(app.textFields["group.name"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["group.create"].isEnabled)
        capture("Criar grupo pelo separador")
        tap("Fechar")
        tab("contacts", "Contactos", destination: app.staticTexts["Ainda não tens contactos."])
        // The lists offer no personal address. This is where the shortcut was.
        XCTAssertFalse(app.buttons["address.open"].exists)
        capture("Contactos")
        tab("notes", "Cofre", destination: app.buttons["xauxat.vault.primary"])
        capture("Cofre")
        tap("xauxat.vault.primary", requireHittable: true)
        if app.buttons["vault.separate"].waitForExistence(timeout: 3) {
            tap("vault.separate", requireHittable: true)
        }
        XCTAssertTrue(app.secureTextFields["vault.pin"].waitForExistence(timeout: 8))
        tap("vault.close", requireHittable: true)
        tap("xauxat.vault.add", requireHittable: true)
        XCTAssertTrue(app.buttons["vault.app"].waitForExistence(timeout: 8))
        tap("vault.close", requireHittable: true)
        // Disabled in the app this test drives: it is built without an access
        // file, so groups never activate, and that alone disables the button
        // whatever the plan. This pins the state of this build, not the Plus
        // rule, and an untapped button says nothing about what it answers.
        let shared = app.buttons["xauxat.vault.createShared"]
        XCTAssertTrue(shared.waitForExistence(timeout: 10))
        XCTAssertFalse(shared.isEnabled, "groups are not active in this build")
        tap("xauxat.vault.options", requireHittable: true)
        tap("Editar cofre", requireHittable: true)
        tap("vault.close", requireHittable: true)
        tab("settings", "Definições", destination: app.buttons["account.profile"])
        capture("Definições")
        // The original exposes no personal address in settings or lists.
        XCTAssertFalse(app.buttons["settings.address"].exists)
        checkReady("account.plus")
        tap("account.profile")
        // The name is an editable field now, no longer a button.
        XCTAssertTrue(app.textFields["account.name"].waitForExistence(timeout: 10))
        capture("Perfil")
        tap("Fechar")
        XCTAssertTrue(app.buttons["account.privacy"].waitForExistence(timeout: 10))
        // Settings mirror the original: no transfer to another iPhone.
        XCTAssertFalse(app.buttons["account.transfer"].exists)
        tap("account.privacy")
        XCTAssertTrue(app.buttons["account.appLock"].waitForExistence(timeout: 10))
        capture("Privacidade")
        // Disabled for the same reason: without active groups there are no
        // group privacy settings. With an access file compiled in they get
        // a default and this button would be enabled; not covered here.
        let archive = app.buttons["xauxat.settings.archivePIN"]
        XCTAssertTrue(archive.waitForExistence(timeout: 10))
        XCTAssertFalse(archive.isEnabled, "groups are not active in this build")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["account.profile"].waitForExistence(timeout: 10))
        let lock = app.buttons["settings.lock"]
        for _ in 0..<3 {
            if lock.isHittable { break }
            app.swipeUp()
        }
        capture("Apoio")
        tap("settings.lock")
        enterPIN("profile.pin", candidate: "000000")
        tap("profile.unlock")
        let feedback = app.staticTexts["profile.pinStatus"]
        XCTAssertTrue(feedback.waitForExistence(timeout: 10))
        XCTAssertEqual(feedback.label, "PIN incorreto. Restam 2 tentativas.")
        unlock()
        XCTAssertTrue(app.staticTexts["Ainda não tens conversas."].waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.secureTextFields["profile.pin"].waitForExistence(timeout: 10))
        XCTAssertFalse(feedback.exists)
        unlock()
        XCTAssertTrue(app.staticTexts["Ainda não tens conversas."].waitForExistence(timeout: 10))
    }
}
