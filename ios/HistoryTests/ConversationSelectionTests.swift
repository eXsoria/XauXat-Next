import XCTest
@testable import XauXatNext

final class ConversationSelectionTests: XCTestCase {
    private func row(_ n: Int, outgoing: Bool = false) -> XauHistory.Message {
        XauHistory.Message(id: Data(repeating: UInt8(n), count: 16),
                           text: "Mensagem \(n)", state: outgoing ? .delivered : .received)
    }

    func testDirectionAndTimelineOrderSurviveSelectionButNotAnEditOrLock() throws {
        let session = ConversationBookmark()
        var selection = ConversationSelection(session)
        let incoming = row(1), sent = row(1, outgoing: true)
        let rows = [incoming, sent]
        selection.toggle(sent)
        selection.toggle(incoming)
        XCTAssertEqual(selection.count, 2)
        let exports = try XCTUnwrap(selection.forwards(in: rows, for: session))
        XCTAssertEqual(exports.map { $0.forward(in: rows)?["direction"] }, ["received", "sent"])
        XCTAssertNil(selection.removals(in: rows, for: ConversationBookmark()))
        XCTAssertNil(selection.forwards(in: rows, for: ConversationBookmark()))
        let replacement = XauHistory.Message(id: sent.id, text: "Outro", state: sent.state)
        XCTAssertNil(selection.removals(in: [incoming, replacement], for: session))
        XCTAssertNil(selection.forwards(in: [incoming, replacement], for: session))
        let before = selection.version
        selection.retain([incoming.rowID])
        XCTAssertNotEqual(selection.version, before)
        XCTAssertEqual(selection.removals(in: rows, for: session)?.count, 1)
        selection.toggle(incoming)
        XCTAssertNil(selection.forwards(in: rows, for: session))
    }

    func testDifferentLimitsAndProtectedMessages() {
        let session = ConversationBookmark()
        var selection = ConversationSelection(session)
        let rows = (0...200).map { row($0) }
        for item in rows.prefix(20) { selection.toggle(item) }
        XCTAssertEqual(selection.forwards(in: rows, for: session)?.count, 20)
        for item in rows.dropFirst(20) { selection.toggle(item) }
        XCTAssertNil(selection.forwards(in: rows, for: session))
        XCTAssertEqual(selection.removals(in: rows, for: session)?.count, 200)
        let protected = XauHistory.Message(id: Data(repeating: 3, count: 16),
            text: "🔒 XauXat protected content. Update XauXat to unlock it.\nxauxat-code-lock:v1:x", state: .received)
        var other = ConversationSelection(session)
        other.toggle(protected)
        XCTAssertNil(other.forwards(in: [protected], for: session))
        XCTAssertEqual(other.removals(in: [protected], for: session)?.count, 1)
    }
}
