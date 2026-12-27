import XCTest
@testable import XauXatNext

final class XauBubbleHeaderTests: XCTestCase {
    typealias Style = ConversationTheme.Style

    func testTheLightThemeUsesTheContextColoursOfTheOriginal() {
        XCTAssertEqual(Style.context(dark: false, outgoing: true), .init(red: 214, green: 202, blue: 181))
        XCTAssertEqual(Style.context(dark: false, outgoing: false), .init(red: 246, green: 244, blue: 240))
    }

    func testTheDarkThemeHasNoContextColourOfItsOwn() {
        XCTAssertNil(Style.context(dark: true, outgoing: true))
        XCTAssertNil(Style.context(dark: true, outgoing: false))
    }

    func testAQuoteOfOnesOwnMessageGivesALineToTheName() {
        XCTAssertEqual(XauQuotedText.lines(own: true), 2)
        XCTAssertEqual(XauQuotedText.lines(own: false), 3)
    }

    func testTheStripReachesTheEdgesTheBubblePads() {
        XCTAssertEqual(XauBubbleHeaderInset.side, 14)
        XCTAssertEqual(XauBubbleHeaderInset.top, 6)
    }
}
