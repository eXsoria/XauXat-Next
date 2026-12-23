import XCTest
@testable import XauXatNext

final class ConversationErasureTests: XCTestCase {
    typealias Row = XauHistory.Message
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func row(_ n: UInt8, _ state: XauHistory.State = .received, text: String = "Café 👋") -> Row {
        Row(id: Data(repeating: n, count: 16), text: text, state: state)
    }

    func testExactDirectionAndUTF8RegardlessOfReceiptChanges() throws {
        let received = row(1)
        let sent = row(1, .accepted)
        let selection = try XCTUnwrap(ConversationErasure(received))
        let id = received.id.base64EncodedString()
        XCTAssertEqual(selection.command(in: [sent, received]),
                       ["op": "erase", "id": id, "direction": "received", "expected": received.text])
        XCTAssertNil(selection.command(in: [sent]))
        XCTAssertNil(selection.command(in: [row(1, text: "Cafe\u{301} 👋")]))
        XCTAssertNil(selection.command(in: [row(1, text: "Outro")]))
        XCTAssertNil(selection.command(in: []))
        XCTAssertEqual(ConversationErasure(sent)?.command(in: [received, row(1, .read)]),
                       ["op": "erase", "id": id, "direction": "sent", "expected": sent.text])
        XCTAssertNil(ConversationErasure(Row(id: Data([1]), text: "Olá", state: .received)))
    }

    func testCanEraseQueuedAndRefusedButNeverAnInflightPacket() throws {
        for state: XauHistory.State in [.received, .queued, .rejected, .accepted, .delivered, .read] {
            XCTAssertNotNil(ConversationErasure(row(2, state)))
        }
        let request = try XCTUnwrap(ConversationErasure(row(2, .queued)))
        var edit = row(2, .delivered)
        edit.editPending = true
        var reaction = row(2, .accepted)
        reaction.reactions = ConversationReactions(pending: true)
        for pending in [row(2, .sending), row(2, .uncertain), edit, reaction] {
            XCTAssertNil(ConversationErasure(pending))
            XCTAssertNil(request.command(in: [pending]))
        }
    }

    func testOnlyOffersMarkToSenderWithinOneDay() throws {
        var sent = row(3, .accepted)
        sent.editableUntil = now.addingTimeInterval(86_400)
        let selection = try XCTUnwrap(ConversationErasure(sent))
        XCTAssertFalse(selection.canMarkForEveryone(at: now.addingTimeInterval(-1)))
        XCTAssertTrue(selection.canMarkForEveryone(at: now))
        XCTAssertTrue(selection.canMarkForEveryone(at: now.addingTimeInterval(86_399)))
        XCTAssertFalse(selection.canMarkForEveryone(at: now.addingTimeInterval(86_400)))
        for state: XauHistory.State in [.received, .queued, .rejected] {
            var other = row(3, state)
            other.editableUntil = sent.editableUntil
            XCTAssertFalse(try XCTUnwrap(ConversationErasure(other)).canMarkForEveryone(at: now))
        }
    }

    func testDismissesOnlyRelatedComposerAndStaleActionsWithoutSendingDraft() throws {
        var source = row(4, .accepted)
        source.editableUntil = now.addingTimeInterval(60)
        source.reactions = ConversationReactions(enabled: true)
        let other = row(4)
        let export = try XCTUnwrap(ConversationExport(source))
        let reaction = try XCTUnwrap(ConversationReactions.Selection(source).change(.up))
        let draft = ConversationInput(text: "Rascunho")
        var context = ConversationContext()
        XCTAssertTrue(context.select(source))
        let session = try XCTUnwrap(context.reply?.session)
        context.reconcile(in: [source])
        XCTAssertEqual(context.reply?.session, session)
        context.reconcile(in: [other])
        XCTAssertNil(context.reply)
        XCTAssertNil(context.command(text: draft.text, session: session, rows: [other]))
        XCTAssertEqual(draft.text, "Rascunho")
        context.edit = try XCTUnwrap(ConversationEdit(source, now: now))
        context.reconcile(in: [other])
        XCTAssertNil(context.edit)
        XCTAssertNil(export.text(in: [other]))
        XCTAssertNil(reaction.command(in: [other]))
    }

    func testQuoteUsesOnlyRowsRemainingInFreshSnapshot() throws {
        let deleted = row(5)
        let reference: [String: Any] = ["id": deleted.id.base64EncodedString(), "outgoing": false, "version": 0]
        let reply: [String: Any] = ["id": row(6).id.base64EncodedString(), "state": 6,
                                    "text": "Resposta", "quote": reference]
        let data = try JSONSerialization.data(withJSONObject: [
            "phase": "active", "link": "", "name": "Pessoa", "rows": [reply]
        ])
        let rows = try PairedSnapshot(data: data).rows
        let remaining = try XCTUnwrap(rows.first)
        XCTAssertNil(remaining.quote?.target)
        XCTAssertEqual(remaining.quote?.displayText, "Mensagem indisponível")
        XCTAssertNil(ConversationExport(remaining, part: .quote))
        let bookmark = ConversationBookmark()
        XCTAssertFalse(bookmark.openQuote(from: remaining.rowID, target: deleted.rowID, in: rows))
        XCTAssertFalse(bookmark.openResult(deleted.rowID, in: rows, query: "Café"))
        XCTAssertTrue(ConversationWindow.matches(rows, query: "Café").isEmpty)
    }

    func testErasingFromSearchDoesNotEvictReadingPositionFromPage() throws {
        let initial = (0..<150).map { row(UInt8($0)) }
        let bookmark = ConversationBookmark()
        var window = ConversationWindow(count: initial.count)
        window.showEarlier()
        let top = window.lowerBound
        bookmark.record(initial[top].rowID, atEnd: false, covered: false)
        var after = Array(initial.dropFirst())
        bookmark.reconcile(from: initial, to: after)
        XCTAssertEqual(bookmark.visible(in: after, window: window).first?.rowID, initial[top].rowID)
        XCTAssertEqual(bookmark.opening(in: after, unread: 2), top - 1)
        let before = after
        after.remove(at: top - 1)
        bookmark.reconcile(from: before, to: after)
        XCTAssertEqual(bookmark.first, initial[top + 1].rowID)
        bookmark.record(initial[149].rowID, atEnd: false, covered: false)
        bookmark.reconcile(from: after, to: Array(after.dropLast()))
        XCTAssertEqual(bookmark.first, initial[148].rowID)
        bookmark.reconcile(from: after, to: [])
        XCTAssertNil(bookmark.first)
    }
}
