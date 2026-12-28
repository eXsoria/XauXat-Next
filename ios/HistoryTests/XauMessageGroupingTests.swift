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

    func testGroupHeadersFollowIdentityAndTailsFollowPauses() throws {
        func sample(_ id: String, _ author: String, _ seconds: Int, sent: Bool = false) throws -> GroupResponse.Row {
            let json = """
            {"id":"\(id)","author":"\(author)","name":"Alex","text":"Olá","outgoing":\(sent),
             "createdMs":\(seconds * 1000),"deleted":false,"edited":false}
            """
            return try JSONDecoder().decode(GroupResponse.Row.self, from: Data(json.utf8))
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let rows = try [sample("a", "1", 1), sample("b", "1", 61), sample("c", "1", 122),
                        sample("d", "2", 125), sample("e", "me", 126, sent: true),
                        sample("f", "2", 86_399), sample("g", "2", 86_401)]
        let lines = XauMessageGrouping.groupLines(rows, calendar: calendar)
        XCTAssertEqual(lines.map(\.id), rows.map(\.id))
        XCTAssertEqual(lines.map(\.showsAuthor), [true, false, false, true, false, true, true])
        XCTAssertEqual(lines.map(\.closes), [false, true, true, true, true, true, true])
        XCTAssertEqual(lines.filter { $0.day != nil }.map(\.id), ["a", "g"])
        XCTAssertTrue(XauMessageGrouping.groupLines([]).isEmpty)
        XCTAssertEqual(XauMessageGrouping.groupWidth(in: 390), 262.08, accuracy: 0.001)
        XCTAssertEqual(XauMessageGrouping.groupWidth(in: 20), 0)
    }

    func testEmojiAndMediaPresentation() {
        XCTAssertEqual(XauChatShape.emojiSize(" 👍🏽🇵🇹❤️ "), 48)
        XCTAssertEqual(XauChatShape.emojiSize("😀😀😀😀😀"), 36)
        for text in ["", "1", "Bom dia 👋", "🙂\n🙂", "😀😀😀😀😀😀"] {
            XCTAssertNil(XauChatShape.emojiSize(text))
        }
        var file = ConversationAttachment(name: "foto.jpg", kind: "image", size: 80, ready: true,
                                          cancelled: false, preview: nil)
        XCTAssertTrue(file.hidesTail(caption: ""))
        XCTAssertTrue(file.hidesTail(caption: file.name))
        XCTAssertFalse(file.hidesTail(caption: "Legenda"))
        file.mode = "view_once"
        XCTAssertFalse(file.hidesTail(caption: ""))
    }

    func testPullSearchDoesNotCompeteWithAnOpenGestureOrActiveQuery() {
        for visible in [false, true] {
            let threshold: CGFloat = visible ? -28 : 38
            XCTAssertTrue(XauSearchPull.changesSearch(distance: threshold, visible: visible, swiping: false, query: ""))
            XCTAssertFalse(XauSearchPull.changesSearch(distance: threshold * 0.9, visible: visible, swiping: false, query: ""))
            XCTAssertFalse(XauSearchPull.changesSearch(distance: threshold * 2, visible: visible, swiping: true, query: ""))
            XCTAssertFalse(XauSearchPull.changesSearch(distance: threshold * 2, visible: visible, swiping: false, query: "Olá"))
        }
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
