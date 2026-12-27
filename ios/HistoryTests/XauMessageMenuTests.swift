import XCTest
@testable import XauXatNext

final class XauMessageMenuTests: XCTestCase {
    func testAReceivedTextFollowsTheOrderOfTheOriginal() {
        XCTAssertEqual(XauMessageMenu.items(react: true, reply: true, export: true, edit: false, forward: true,
                                            report: true, select: true),
                       [.react, .reply, .share, .copy, .forward, .information, .erase, .report, .separator, .select])
    }

    func testASentTextCanBeEditedBeforeForwardingAndIsNeverReported() {
        XCTAssertEqual(XauMessageMenu.items(react: true, reply: true, export: true, edit: true, forward: true,
                                            report: false, select: true),
                       [.react, .reply, .share, .copy, .edit, .forward, .information, .erase, .separator, .select])
    }

    func testAMessageThatCannotBeSelectedHasNoSeparatorOrEntry() {
        XCTAssertEqual(XauMessageMenu.items(react: false, reply: false, export: false, edit: false, forward: false,
                                            report: false, select: false),
                       [.information, .erase])
    }
}
