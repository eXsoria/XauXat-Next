import XCTest
@testable import XauXatNext

final class XauMessageGroupingTests: XCTestCase {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    func testTheLastMessageEndsItsGroup() {
        XCTAssertTrue(XauMessageGrouping.closes(outgoing: true, at: start, next: nil))
    }

    func testAMessageOfTheOtherSideEndsTheGroup() {
        XCTAssertTrue(XauMessageGrouping.closes(outgoing: true, at: start, next: (false, start.addingTimeInterval(1))))
        XCTAssertTrue(XauMessageGrouping.closes(outgoing: false, at: start, next: (true, start.addingTimeInterval(1))))
    }

    func testMoreThanAMinuteEndsTheGroup() {
        XCTAssertFalse(XauMessageGrouping.closes(outgoing: true, at: start, next: (true, start.addingTimeInterval(60))))
        XCTAssertTrue(XauMessageGrouping.closes(outgoing: true, at: start, next: (true, start.addingTimeInterval(61))))
    }

    func testAnUnknownTimeKeepsTheSameSideTogether() {
        XCTAssertFalse(XauMessageGrouping.closes(outgoing: false, at: nil, next: (false, start)))
        XCTAssertFalse(XauMessageGrouping.closes(outgoing: false, at: start, next: (false, nil)))
    }

    func testATimelineMarksTheLastOfEachGroupAndEveryNotice() {
        func message(_ byte: UInt8, _ state: XauHistory.State, after seconds: TimeInterval) -> XauHistory.Message {
            var row = XauHistory.Message(id: Data(repeating: byte, count: 16), text: "A", state: state)
            row.createdAt = start.addingTimeInterval(seconds)
            return row
        }
        let rows = [message(1, .received, after: 0), message(2, .received, after: 30),
                    message(3, .accepted, after: 40), message(4, .accepted, after: 50),
                    message(5, .accepted, after: 200)]
        let notice = ContactNameChange(id: Data([9]), fromName: "A", toName: "B", createdAt: nil, afterRows: 4)
        let entries = Array(ConversationEntry.ordered(rows, changes: [notice]))
        XCTAssertEqual(entries.count, 6)
        let closing = XauMessageGrouping.closing(entries)
        let expected: [Bool] = entries.map {
            guard let row = $0.message else { return true }
            // 2 ends the received pair, 4 is followed by the notice, 5 is last.
            return [2, 4, 5].contains(row.id.first)
        }
        XCTAssertEqual(entries.map { closing.contains($0.id) }, expected)
    }

    func testRoomBelowARowFollowsTheGroup() {
        XCTAssertEqual(XauMessageGrouping.gap(closes: false), 2)
        XCTAssertEqual(XauMessageGrouping.gap(closes: true), 10)
    }

    func testBubblesTakeAtMostTheShareOfTheOriginal() {
        XCTAssertEqual(XauMessageGrouping.width(in: 390), (390 - 32) * 0.84, accuracy: 0.001)
        XCTAssertEqual(XauMessageGrouping.width(in: 20), 0)
    }

    func testAHiddenTailKeepsTheRadiusOfABubble() {
        let size = CGSize(width: 200, height: 80)
        let last = XauChatShape.Bubble(size: size, roundness: 1, tail: true)
        let middle = XauChatShape.Bubble(size: size, roundness: 1, tail: true, shown: false)
        let off = XauChatShape.Bubble(size: size, roundness: 1, tail: false)
        XCTAssertEqual(last.tailWidth, 9)
        XCTAssertEqual(middle.tailWidth, 0)
        XCTAssertEqual(middle.radiusX, last.radiusX)
        XCTAssertEqual(middle.radiusX, 21.6, accuracy: 0.001)
        XCTAssertEqual(off.radiusX, 18, accuracy: 0.001)
    }
}
