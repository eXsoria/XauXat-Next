import XCTest

final class PrivacyTests: XCTestCase {
    @MainActor
    func testSwipeAndMute() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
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
}
