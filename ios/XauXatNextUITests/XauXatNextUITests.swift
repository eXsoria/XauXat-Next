import XCTest

final class XauXatNextUITests: XCTestCase {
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
        func unlock(_ candidate: String? = nil) {
            for digit in candidate ?? pin {
                tap("profile.digit.\(digit)", requireHittable: true)
            }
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
        // Exercise the gesture in the empty list as well as the visible
        // search field. Start clear of the primary action and tab bar.
        func checkListSearch(_ id: String, _ screen: String) {
            let field = app.textFields[id].firstMatch
            let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.21, dy: 0.45))
            let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.21, dy: 0.67))
            XCTAssertFalse(field.exists)
            start.press(forDuration: 0.1, thenDragTo: end)
            assertTransition(field.waitForExistence(timeout: 5), "Revelar pesquisa em " + screen)
            capture("Pesquisa em " + screen)
            end.press(forDuration: 0.1, thenDragTo: start)
            waitForDismissal(field, "Fechar pesquisa em " + screen, timeout: 5)
        }
        checkListSearch("xauxat.search", "Conversas")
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
        tap("people.privateQR", requireHittable: true)
        XCTAssertTrue(app.buttons["invite.expiry"].waitForExistence(timeout: 8))
        capture("Convite")
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.82, dy: 0.45))
        let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.45))
        right.press(forDuration: 0.1, thenDragTo: left)
        XCTAssertTrue(app.buttons["invite.photo"].waitForExistence(timeout: 8))
        waitForDismissal(app.buttons["invite.expiry"].firstMatch, "Sair de Criar QR", timeout: 5)
        left.press(forDuration: 0.1, thenDragTo: right)
        XCTAssertTrue(app.buttons["invite.expiry"].waitForExistence(timeout: 8))
        tap("invite.info", requireHittable: true)
        XCTAssertTrue(app.buttons["invite.info.close"].waitForExistence(timeout: 10))
        capture("Ajuda QR")
        tap("invite.info.close")
        tap("Fechar")
        tap("contact.scan", requireHittable: true)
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
        checkReady("people.conversation")
        tap("Fechar")
        tab("groups", "Grupos", destination: app.staticTexts["Ainda não tens grupos."])
        capture("Grupos")
        checkListSearch("xauxat.search.groups", "Grupos")
        tap("Novo grupo ou convite")
        XCTAssertTrue(app.buttons["people.privateQR"].waitForExistence(timeout: 8))
        tap("xauxat.newGroup", requireHittable: true)
        XCTAssertTrue(app.textFields["group.name"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["group.create"].isEnabled)
        capture("Criar grupo pelo separador")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["people.conversation"].waitForExistence(timeout: 8))
        tap("Fechar")
        tab("contacts", "Contactos", destination: app.staticTexts["Ainda não tens contactos."])
        // The lists offer no personal address. This is where the shortcut was.
        XCTAssertFalse(app.buttons["address.open"].exists)
        capture("Contactos")
        checkListSearch("xauxat.search", "Contactos")
        tab("notes", "Cofre", destination: app.buttons["xauxat.vault.primary"])
        capture("Cofre")
        tap("xauxat.vault.primary", requireHittable: true)
        if app.buttons["vault.separate"].waitForExistence(timeout: 3) {
            tap("vault.separate", requireHittable: true)
        }
        XCTAssertTrue(app.buttons["profile.digit.0"].waitForExistence(timeout: 8))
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
        tap("account.description")
        let editor = app.descendants(matching: .any)["account.description.text"].firstMatch
        assertTransition(editor.waitForExistence(timeout: 10), "Editar a descrição")
        capture("Descrição do perfil")
        app.navigationBars.buttons.firstMatch.tap()
        waitForDismissal(editor, "Regressar ao perfil", timeout: 10)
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
        // Exercise the real routes without starting a purchase, a network
        // check, a notification request, or an external support conversation.
        func visitSettings(_ entryID: String, _ destinationID: String, _ title: String) {
            let item = app.buttons[entryID].firstMatch
            for _ in 0..<3 {
                if item.exists && item.isHittable { break }
                app.swipeUp()
            }
            tap(entryID, requireHittable: true)
            let marker = app.descendants(matching: .any)[destinationID].firstMatch
            assertTransition(marker.waitForExistence(timeout: 10), title)
            let back = app.navigationBars.buttons.firstMatch
            waitForInteraction(back, title)
            capture(title)
            back.tap()
            waitForDismissal(marker, "Voltar de " + title, timeout: 10)
            assertTransition(item.waitForExistence(timeout: 10), "Regressar às definições")
        }
        visitSettings("account.identities", "account.create", "Identidades")
        visitSettings("account.notifications", "notifications.off", "Entrega de notificações")
        visitSettings("account.calls", "calls.servers", "Chamadas")
        visitSettings("xauxat.settings.appearance", "xauxat.settings.theme.system", "Aspeto")
        visitSettings("settings.tor", "privateConnection.check", "Ligação privada")
        visitSettings("account.help", "account.support", "Ajuda")
        visitSettings("account.about", "account.copyVersion", "Acerca do XauXat")
        let lock = app.buttons["settings.lock"]
        for _ in 0..<3 {
            if lock.isHittable { break }
            app.swipeUp()
        }
        capture("Apoio")
        tap("settings.lock")
        unlock("000000")
        let feedback = app.staticTexts["profile.pinStatus"]
        XCTAssertTrue(feedback.waitForExistence(timeout: 10))
        XCTAssertEqual(feedback.label, "PIN incorreto. Restam 2 tentativas.")
        unlock()
        XCTAssertTrue(app.staticTexts["Ainda não tens conversas."].waitForExistence(timeout: 10))
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["profile.digit.0"].waitForExistence(timeout: 10))
        XCTAssertFalse(feedback.exists)
        unlock()
        XCTAssertTrue(app.staticTexts["Ainda não tens conversas."].waitForExistence(timeout: 10))
    }
}
