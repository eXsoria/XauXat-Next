import XCTest

final class XauXatNextUITests: XCTestCase {
    @MainActor
    func testAGroup() { exercise(false, false) }
    @MainActor func testBFast() { exercise(false, true) }
    @MainActor func testCWithoutMenu() { exercise(true, false) }
    @MainActor func exercise(_ plain: Bool, _ fast: Bool) {
        let app = XCUIApplication()
        if plain { app.launchArguments.append("plain") }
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
        if fast { room.swipeLeft() } else {
        start.press(forDuration: 0.2, thenDragTo: start.withOffset(CGVector(dx: -0.8 * frame.width, dy: 0)),
                    withVelocity: .slow, thenHoldForDuration: 0.3)
        }
        XCTAssertTrue(app.buttons["Trancar"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["searchShown"].exists)
        XCTAssertFalse(app.staticTexts["opened"].exists)
        shot("swipe")
        let row = app.buttons["room-4"].firstMatch
        let initialY = row.frame.minY
        if fast { row.swipeUp() } else { drag(row, 0, -215) }
        shot("scroll")
        if !fast { XCTAssertLessThan(row.frame.minY, initialY - 135) }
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

}
