import XCTest
@testable import XauXatNext

final class ConversationBookmarkTests: XCTestCase {
    private func message(_ number: Int, outgoing: Bool = false) -> XauHistory.Message {
        var id = Data(repeating: 0, count: 16)
        id[0] = UInt8(number >> 8)
        id[1] = UInt8(number & 255)
        return XauHistory.Message(id: id, text: "Mensagem \(number)", state: outgoing ? .delivered : .received)
    }

    func testOpeningSpansPagesAndCountsOnlyReceivedMessages() throws {
        let rows = (0..<512).map { message($0, outgoing: $0 % 2 == 0) }
        let bookmark = ConversationBookmark()
        XCTAssertNil(bookmark.opening(in: [], unread: 2))
        XCTAssertNil(bookmark.opening(in: rows, unread: 0))
        XCTAssertNil(bookmark.opening(in: rows, unread: 257))
        XCTAssertEqual(bookmark.opening(in: rows, unread: 256), 1)
        let index = try XCTUnwrap(bookmark.opening(in: rows, unread: 201))
        XCTAssertEqual(index, 111)
        var window = ConversationWindow(count: rows.count, openingAt: index)
        XCTAssertFalse(window.following)
        XCTAssertTrue(window.rows(in: rows).indices.contains(index))
        XCTAssertTrue(window.rows(in: rows).indices.contains(index - 1))
        window.jumpToLatest(count: rows.count)
        XCTAssertTrue(window.following)
        XCTAssertEqual(window.rows(in: rows).startIndex, 464)
    }

    func testJumpToSearchResultScopesIDsByDirectionAndSurvivesChanges() {
        var rows = [message(1), message(1, outgoing: true)] + (2..<200).map { message($0) }
        let bookmark = ConversationBookmark()
        bookmark.record(rows[1].rowID, atEnd: false, covered: false)
        // An overlay and a transient empty layout during a resize do not
        // replace the user's chosen position in the main conversation.
        bookmark.record(rows[51].rowID, atEnd: true, covered: true)
        bookmark.record(nil, atEnd: false, covered: false)
        rows.insert(message(0), at: 0)
        rows.append(message(200))
        XCTAssertEqual(bookmark.opening(in: rows, unread: 1), 2)
        rows.remove(at: 2)
        XCTAssertEqual(bookmark.opening(in: rows, unread: 1), rows.count - 1)
        bookmark.record(rows.last?.rowID, atEnd: true, covered: false)
        XCTAssertNil(bookmark.first)
        XCTAssertNil(bookmark.opening(in: rows, unread: 0))
    }

    func testViewportFindsFirstIntersectingBubbleInAnyLayoutOrder() {
        let windows: [(CGFloat, CGFloat)] = [(-510, 0), (-1, 120), (121, 500), (480, 540)]
        for order in [[0, 1, 2, 3], [3, 2, 0, 1]] {
            var combined = ConversationViewport()
            for i in order {
                combined.combine(ConversationViewport(row: message(i).rowID, minY: windows[i].0,
                                                      maxY: windows[i].1, height: 480))
            }
            XCTAssertEqual(combined.first, message(1).rowID)
            XCTAssertFalse(combined.atEnd)
            combined.combine(ConversationViewport(atEnd: true))
            XCTAssertTrue(combined.atEnd)
        }
    }

    func testPartiallyHiddenTailPreservesTheUnreadButtonAndReopeningPosition() {
        let rows = [message(1), message(2)]
        let bookmark = ConversationBookmark()
        let tail = ConversationReadMarker.Tail(session: UUID(), incoming: rows[1].id)
        var window = ConversationWindow(count: rows.count)
        for end: CGFloat in [610, 600.51, 600.5, 600] {
            let position = ConversationViewport(end: end, height: 600)
            XCTAssertEqual(position.atEnd, tail.visible(end: end, height: 600) != nil)
            window.setAtEnd(position.atEnd, covered: false)
            bookmark.record(rows[0].rowID, atEnd: position.atEnd, covered: false)
            XCTAssertEqual(window.following, end <= 600.5)
            XCTAssertEqual(bookmark.opening(in: rows, unread: 1), end <= 600.5 ? 1 : 0)
        }
        XCTAssertFalse(ConversationViewport(end: 0, height: 600).atEnd)
        XCTAssertFalse(ConversationViewport(end: 1, height: 0).atEnd)
    }

    @MainActor func testLockDiscardsBookmarkAndIgnoresLateCallbacks() async {
        let chat = PairedConversation(access: nil)
        let other = PairedConversation(access: nil)
        let expired = chat.bookmark
        expired.record(message(1).rowID, atEnd: false, covered: false)
        XCTAssertNotNil(chat.bookmark.first)
        XCTAssertNil(other.bookmark.first)
        chat.lock()
        expired.record(message(2).rowID, atEnd: false, covered: false)
        XCTAssertNil(chat.bookmark.first)
    }
}
