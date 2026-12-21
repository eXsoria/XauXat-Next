import XCTest

final class PeopleTests: XCTestCase {
    @MainActor
    func testPrivateInvite() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()

        func tap(_ id: String) {
            let item = app.descendants(matching: .any).matching(identifier: id).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 15), id)
            item.tap()
        }

        tap("enterDemo")
        tap("Nova conversa")
        tap("people.privateQR")
        tap("people.makeInvite")
        XCTAssertTrue(app.staticTexts["0 de 1 utilizações"].waitForExistence(timeout: 12))
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "Convite local"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
