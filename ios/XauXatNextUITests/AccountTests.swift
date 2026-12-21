import XCTest

final class AccountTests: XCTestCase {
    @MainActor
    func testOnboardingAndDeliveryNotice() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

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
}
