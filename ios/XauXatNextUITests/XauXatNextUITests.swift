import XCTest

final class XauXatNextUITests: XCTestCase {
    @MainActor
    func testDemo() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchInPortuguese()

        func capture(_ name: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        func tap(_ id: String) {
            let element = app.descendants(matching: .any).matching(identifier: id).firstMatch
            XCTAssertTrue(element.waitForExistence(timeout: 8), id)
            element.tap()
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
        func bubble(_ text: String) -> XCUIElement {
            app.descendants(matching: .any)
                .matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "message.bubble", text))
                .firstMatch
        }
        func back() {
            app.navigationBars.buttons.firstMatch.tap()
        }

        XCTAssertTrue(app.buttons["enterDemo"].waitForExistence(timeout: 12))
        capture("Boas-vindas")
        tap("enterDemo")
        XCTAssertTrue(app.staticTexts["Conversas"].waitForExistence(timeout: 8))
        capture("Conversas")
        tap("thread.ines")
        let editor = app.textFields["composer"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        capture("Conversa")
        editor.tap()
        editor.typeText("Teste local")
        tap("composer.send")
        XCTAssertTrue(bubble("Teste local").waitForExistence(timeout: 5))
        back()
        tap("thread.tiago")
        XCTAssertTrue(bubble("Combinado, às dez.").waitForExistence(timeout: 5))
        XCTAssertFalse(bubble("Teste local").exists)
        back()
        tab("groups", "Grupos")
        XCTAssertTrue(app.staticTexts["Grupos"].waitForExistence(timeout: 5))
        tab("contacts", "Contactos")
        XCTAssertTrue(app.staticTexts["Contactos"].waitForExistence(timeout: 5))
        tap("thread.ines")
        XCTAssertTrue(bubble("Teste local").waitForExistence(timeout: 5))
        XCTAssertFalse(bubble("Combinado, às dez.").exists)
        back()
        tab("notes", "Cofre")
        XCTAssertTrue(app.staticTexts["Cofre"].waitForExistence(timeout: 5))
        capture("Cofre")
        tab("settings", "Definições")
        tap("xauxat.settings.appearance")
        for mode in ["dark", "light"] {
            let id = "xauxat.settings.theme.\(mode)"
            tap(id)
            let button = app.buttons[id]
            let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "selected == true"), object: button)
            XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed)
            capture("Aspeto-\(mode)")
        }
    }
}
