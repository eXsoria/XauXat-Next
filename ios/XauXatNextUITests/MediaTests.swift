import XCTest

final class MediaTests: XCTestCase {
    @MainActor
    func testPrivateCaptionDoesNotBecomeText() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchInPortuguese()
        func tap(_ id: String) {
            let item = app.descendants(matching: .any).matching(identifier: id).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout: 12), id)
            item.tap()
        }
        tap("enterDemo")
        tap("thread.ines")
        tap("media.attach")
        let photos = app.buttons["Fotografias"].firstMatch
        XCTAssertTrue(photos.waitForExistence(timeout: 8))
        photos.tap()
        tap("media.sample.Praia")
        tap("media.pick")
        let editor = app.textFields["composer"]
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        let empty = editor.value as? String
        editor.tap()
        let caption = "729164"
        editor.typeText(caption)
        let complete = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", caption), object: editor)
        XCTAssertEqual(XCTWaiter.wait(for: [complete], timeout: 12), .completed)
        app.navigationBars.buttons.firstMatch.tap()
        tap("thread.ines")
        XCTAssertTrue(editor.waitForExistence(timeout: 8))
        XCTAssertEqual(editor.value as? String, empty)
        XCTAssertFalse(app.buttons["composer.send"].exists)
    }

    @MainActor
    func testMediaAndAudioOnly() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchInPortuguese()

        func element(_ id: String) -> XCUIElement {
            app.descendants(matching: .any).matching(identifier: id).firstMatch
        }
        func tap(_ id: String) {
            let item = element(id)
            XCTAssertTrue(item.waitForExistence(timeout: 12), id)
            item.tap()
        }
        func capture(_ name: String) {
            let attachment = XCTAttachment(screenshot: app.screenshot())
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
        tap("enterDemo")
        tap("thread.ines")
        tap("media.stickers")
        XCTAssertTrue(element("expression-items").waitForExistence(timeout: 8))
        capture("Autocolantes")
        tap("expression.👍")
        tap("call.start")
        XCTAssertTrue(element("call.end").waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Vídeo"].exists)
        capture("Chamada de áudio")
        tap("call.end")
        let mic = element("voice.record")
        XCTAssertTrue(mic.waitForExistence(timeout: 12))
        mic.press(forDuration: 1.2)
        XCTAssertTrue(element("voice.resume").waitForExistence(timeout: 8))
        capture("Prévia de voz")
        tap("voice.cancel")
        tap("media.attach")
        let photos = app.buttons["Fotografias"].firstMatch
        XCTAssertTrue(photos.waitForExistence(timeout: 8))
        photos.tap()
        tap("media.sample.Praia")
        tap("media.sample.Montanha")
        tap("media.pick")
        XCTAssertTrue(element("media.mode").waitForExistence(timeout: 8))
        capture("Anexos")
        tap("composer.send")
        let protected = app.descendants(matching: .any).matching(
            NSPredicate(format: "identifier == %@ AND label CONTAINS %@", "message.bubble", "Ver uma vez")
        )
        XCTAssertTrue(protected.firstMatch.waitForExistence(timeout: 8))
        XCTAssertEqual(protected.count, 2)
    }
}
