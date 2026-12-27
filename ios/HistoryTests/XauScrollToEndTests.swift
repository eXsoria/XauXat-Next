import XCTest
@testable import XauXatNext

final class XauScrollToEndTests: XCTestCase {
    func testTheArrowShowsWhenNothingIsUnread() {
        XCTAssertNil(XauScrollToEnd.count(unread: 0))
        XCTAssertNil(XauScrollToEnd.count(unread: -1))
    }

    func testTheCountReplacesTheArrowAndShortensThousands() {
        XCTAssertEqual(XauScrollToEnd.count(unread: 1), "1")
        XCTAssertEqual(XauScrollToEnd.count(unread: 999), "999")
        XCTAssertEqual(XauScrollToEnd.count(unread: 1000), "1k")
        XCTAssertEqual(XauScrollToEnd.count(unread: 2999), "2k")
    }
}
