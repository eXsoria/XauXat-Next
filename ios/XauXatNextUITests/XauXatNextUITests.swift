import XCTest

final class XauXatNextUITests: XCTestCase {
    @MainActor
    func testDemo() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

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
            if item.exists { item.tap() } else { tap("xauxat.tab.\(id)") }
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
        tap("send")
        let sent = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "Teste local")).firstMatch
        XCTAssertTrue(sent.waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        tab("groups", "Grupos")
        XCTAssertTrue(app.staticTexts["Grupos"].waitForExistence(timeout: 5))
        tab("contacts", "Contactos")
        XCTAssertTrue(app.staticTexts["Contactos"].waitForExistence(timeout: 5))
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
