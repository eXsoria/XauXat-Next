import XCTest

final class AccountTests: XCTestCase {
    @MainActor
    func testOnboardingAndDeliveryNotice() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchInPortuguese()

        func button(_ id: String) -> XCUIElement {
            let item = app.buttons[id]
            XCTAssertTrue(item.waitForExistence(timeout: 15), id)
            return item
        }
        func tap(_ id: String) {
            let item = button(id)
            if !item.isHittable { app.swipeUp() }
            item.tap()
        }
        func capture(_ title: String) {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.name = title
            shot.lifetime = .keepAlways
            add(shot)
        }

        tap("onboarding.start")
        let name = app.textFields["onboarding.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        XCTAssertFalse(button("onboarding.toPIN").isEnabled)
        name.tap()
        name.typeText("@Ana")
        XCTAssertFalse(button("onboarding.toPIN").isEnabled)
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: 4))
        name.typeText("Marta")
        tap("onboarding.toPIN")

        let pin = app.secureTextFields["onboarding.pin"]
        XCTAssertTrue(pin.waitForExistence(timeout: 10))
        XCTAssertFalse(button("onboarding.toNotifications").isEnabled)
        pin.tap()
        pin.typeText("000000")
        tap("onboarding.toNotifications")
        XCTAssertFalse(button("onboarding.finish").isEnabled)
        capture("Notificações")
        tap("delivery.instant")
        capture("Aviso de privacidade")
        tap("delivery.cancel")
        XCTAssertFalse(button("onboarding.finish").isEnabled)
        tap("delivery.off")
        tap("onboarding.finish")
        XCTAssertTrue(app.staticTexts["Conversas"].waitForExistence(timeout: 15))
        let settings = app.tabBars.buttons["Definições"]
        if settings.exists { settings.tap() } else { tap("xauxat.tab.settings") }
        XCTAssertEqual(button("account.profile").label, "Abrir perfil de Marta")
        capture("Perfil de exemplo")
    }

    @MainActor
    func testSwitchPreservesSeparateHistories() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchInPortuguese()
        func tap(_ id: String) {
            let item = app.buttons[id].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 12), id)
            if !item.isHittable { app.swipeUp() }
            item.tap()
        }
        func identities() {
            let tab = app.tabBars.buttons["Definições"]
            if tab.exists { tab.tap() } else { tap("xauxat.tab.settings") }
            tap("account.identities")
        }
        func check(_ text: String, excludes other: String, sending: Bool) {
            tap("thread.ines")
            let field = app.textFields["composer"]
            XCTAssertTrue(field.waitForExistence(timeout: 10))
            if sending {
                field.tap()
                field.typeText(text)
                // The system keyboard also exposes a button labelled "composer.send".
                let send = app.buttons.matching(identifier: "composer.send").firstMatch
                XCTAssertTrue(send.waitForExistence(timeout: 12))
                send.tap()
            }
            func bubble(_ value: String) -> XCUIElement {
                app.descendants(matching: .any)
                    .matching(NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "message.bubble", value))
                    .firstMatch
            }
            XCTAssertTrue(bubble(text).waitForExistence(timeout: 8))
            XCTAssertFalse(bubble(other).exists)
            app.navigationBars.buttons.firstMatch.tap()
        }
        tap("enterDemo")
        check("Texto A", excludes: "Texto B", sending: true)
        identities()
        tap("account.create")
        let name = app.textFields["account.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        name.tap()
        name.typeText("Marta")
        tap("account.save")
        tap("identity.Marta")
        tap("Mudar")
        check("Texto B", excludes: "Texto A", sending: true)
        identities()
        tap("identity.XauXat")
        tap("Mudar")
        check("Texto A", excludes: "Texto B", sending: false)
    }
}
