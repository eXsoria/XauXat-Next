import XCTest

final class VaultTests: XCTestCase {
    @MainActor
    func testVaultRequiresPINOnReentry() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchInPortuguese()
        func tap(_ id: String) {
            let item = app.buttons[id]
            XCTAssertTrue(item.waitForExistence(timeout: 12), id)
            item.tap()
        }
        func enterExample() {
            for digit in "123456" { tap("pin.\(digit)") }
        }
        tap("enterDemo")
        XCTAssertTrue(app.staticTexts["Conversas"].waitForExistence(timeout: 12))
        if app.tabBars.buttons["Cofre"].exists {
            app.tabBars.buttons["Cofre"].tap()
        } else {
            tap("xauxat.tab.notes")
        }
        tap("xauxat.vault.options.notas")
        tap("Selecionar")
        tap("xauxat.vault.delete")
        XCTAssertTrue(app.alerts["Configura primeiro os cofres selecionados"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["pin.1"].exists)
        tap("Fechar")
        tap("Cancelar")
        tap("thread.notas")
        enterExample()
        XCTAssertTrue(app.staticTexts["Confirma o PIN"].waitForExistence(timeout: 8))
        enterExample()
        tap("xauxat.vault.files")
        tap("xauxat.vault.addFile")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "Ficheiros do cofre"
        attachment.lifetime = .keepAlways
        add(attachment)
        tap("Concluir")
        tap("xauxat.vault.close")
        tap("thread.notas")
        XCTAssertTrue(app.staticTexts["Introduz o PIN"].waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["xauxat.vault.files"].exists)
        tap("Cancelar")
        XCTAssertTrue(app.buttons["thread.notas"].waitForExistence(timeout: 8))
    }
}
