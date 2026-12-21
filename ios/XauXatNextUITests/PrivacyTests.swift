import XCTest

final class PrivacyTests: XCTestCase {
    @MainActor
    func testSwipeAndMute() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchInPortuguese()
        let start = app.buttons["enterDemo"]
        XCTAssertTrue(start.waitForExistence(timeout: 15))
        start.tap()
        let row = app.buttons["thread.ines"]
        XCTAssertTrue(row.waitForExistence(timeout: 8))
        row.swipeLeft()
        let more = app.buttons["xauxat.chatAction.more.ines"]
        XCTAssertTrue(more.waitForExistence(timeout: 5))
        more.tap()
        let mute = app.buttons["Silenciar"]
        XCTAssertTrue(mute.waitForExistence(timeout: 6))
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = "Opções da conversa"
        shot.lifetime = .keepAlways
        add(shot)
        mute.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 6))
        row.swipeLeft()
        more.tap()
        XCTAssertTrue(app.buttons["Reativar som"].waitForExistence(timeout: 5))
    }

    @MainActor
    func testAlternateAndReplacement() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchInPortuguese()
        func tap(_ id: String) {
            let item = app.buttons[id].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 12), id)
            item.tap()
        }
        func enter(_ digits: String) {
            for digit in digits { tap("pin.\(digit)") }
        }
        func setup(_ title: String, _ digits: String) {
            tap(title)
            enter(digits)
            XCTAssertTrue(app.staticTexts["Confirma o PIN"].waitForExistence(timeout: 8))
            enter(digits)
            XCTAssertTrue(app.buttons["Alterar PIN da aplicação"].waitForExistence(timeout: 8))
        }
        func returnToApp(_ digits: String) {
            XCUIDevice.shared.press(.home)
            let suspended = app.wait(for: .runningBackground, timeout: 4) || app.state == .runningBackgroundSuspended
            XCTAssertTrue(suspended)
            app.activate()
            XCTAssertTrue(app.staticTexts["Introduz o PIN"].waitForExistence(timeout: 10))
            enter(digits)
        }
        tap("enterDemo")
        let reference = app.buttons["thread.ines"]
        XCTAssertTrue(reference.waitForExistence(timeout: 12))
        let settings = app.tabBars.buttons["Definições"]
        if settings.exists { settings.tap() } else { tap("xauxat.tab.settings") }
        tap("Privacidade e segurança")
        setup("Bloqueio da aplicação", "123456")
        setup("PIN alternativo", "234567")
        setup("PIN de coação", "345678")
        returnToApp("234567")
        XCTAssertTrue(app.staticTexts["Sem resultados"].waitForExistence(timeout: 10))
        XCTAssertFalse(reference.exists)
        tap("Ler código QR")
        tap("Experimentar um convite de canal")
        tap("Subscrever")
        let close = app.alerts["Convite"].buttons["Fechar"]
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        close.tap()
        tap("Fechar")
        let channel = app.buttons["thread.demo-channel"]
        XCTAssertTrue(channel.waitForExistence(timeout: 10))
        returnToApp("123456")
        XCTAssertTrue(reference.waitForExistence(timeout: 10))
        XCTAssertFalse(channel.exists)
        returnToApp("345678")
        XCTAssertTrue(channel.waitForExistence(timeout: 10))
        XCTAssertFalse(reference.exists)
        returnToApp("123456")
        XCTAssertTrue(app.staticTexts["PIN incorreto. Tentativas restantes: 2."].waitForExistence(timeout: 10))
        enter("345678")
        XCTAssertTrue(channel.waitForExistence(timeout: 10))
        XCTAssertFalse(reference.exists)
        returnToApp("234567")
        XCTAssertTrue(app.staticTexts["Sem resultados"].waitForExistence(timeout: 10))
        XCTAssertFalse(channel.exists)
    }
}
