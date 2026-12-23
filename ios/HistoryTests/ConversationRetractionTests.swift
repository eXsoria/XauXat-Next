import XCTest
@testable import XauXatNext

final class ConversationRetractionTests: XCTestCase {
    typealias Row = XauHistory.Message
    typealias JSON = [String: Any]
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func row(_ n: UInt8, _ state: XauHistory.State = .accepted, _ text: String = "Café 👋") -> Row {
        Row(id: Data(repeating: n, count: 16), text: text, state: state,
            editableUntil: state == .received ? nil : now.addingTimeInterval(86_400), createdAt: now)
    }

    private func snapshot(_ values: [JSON]) throws -> [Row] {
        let data = try JSONSerialization.data(withJSONObject: [
            "phase": "active", "link": "", "name": "Pessoa", "rows": values
        ])
        return try PairedSnapshot(data: data).rows
    }

    private func marked(_ n: UInt8, state: Int = 0, pending: Bool = false) -> JSON {
        ["id": row(n).id.base64EncodedString(), "state": state, "text": "Mensagem eliminada",
         "marked_deleted": true, "delete_pending": pending]
    }

    func testRetractRevalidatesDirectionContentsEligibilityAndClock() throws {
        let sent = row(1)
        let selection = try XCTUnwrap(ConversationErasure(sent))
        let expected = ["op": "retract", "id": sent.id.base64EncodedString(), "expected": sent.text]
        XCTAssertEqual(selection.retract(in: [row(1, .received), sent], at: now), expected)
        XCTAssertEqual(selection.retract(in: [sent], fullDelete: true, at: now)?["full_delete"], "yes")
        XCTAssertEqual(selection.retract(in: [row(1, .read)], at: now.addingTimeInterval(86_399)), expected)
        XCTAssertNil(selection.retract(in: [sent], at: now.addingTimeInterval(86_400)))
        XCTAssertNil(selection.retract(in: [sent], at: now.addingTimeInterval(-1)))
        XCTAssertNil(selection.retract(in: [row(1, .accepted, "Cafe\u{301} 👋")], at: now))
        for state: XauHistory.State in [.received, .queued, .uncertain, .sending, .rejected] {
            XCTAssertNil(selection.retract(in: [row(1, state)], at: now))
        }
        var edit = sent
        edit.editPending = true
        var reaction = sent
        reaction.reactions = ConversationReactions(pending: true)
        var changed = sent
        changed.editableUntil = now.addingTimeInterval(20)
        for invalid in [edit, reaction, changed] {
            XCTAssertNil(selection.retract(in: [invalid], at: now))
        }
    }

    func testSnapshotDiscardsAllEarlierContentAndCannotRestoreItThroughAQuote() throws {
        var source = marked(2)
        source["text"] = "não deve aparecer"
        source["previous"] = ["versão antiga"]
        source["edited"] = true
        source["can_react"] = true
        source["reactions"] = [["emoji": "👍", "peer": true, "mine": false] as JSON]
        let ref: JSON = ["id": row(2).id.base64EncodedString(), "outgoing": false, "version": 0]
        source["quote"] = ref
        let other: JSON = ["id": row(3).id.base64EncodedString(), "state": 6, "text": "Resposta", "quote": ref]
        let rows = try snapshot([source, other])
        let item = rows[0]
        XCTAssertTrue(item.markedDeleted)
        XCTAssertEqual(item.text, "Mensagem eliminada")
        XCTAssertEqual(item.status, "Marcada como eliminada")
        XCTAssertNil(item.quote)
        XCTAssertNil(item.editableUntil)
        XCTAssertFalse(item.edited || item.canEdit(at: now) || item.canReply)
        XCTAssertTrue(item.previous.isEmpty && item.reactions.entries.isEmpty)
        XCTAssertTrue(ConversationReactions.Selection(item).available.isEmpty)
        XCTAssertNil(ConversationExport(item))
        XCTAssertNil(rows[1].quote?.target)
        XCTAssertEqual(rows[1].quote?.displayText, "Mensagem indisponível")
        XCTAssertNil(ConversationExport(rows[1], part: .quote))
        XCTAssertEqual(ConversationWindow.matches(rows, query: "").count, 2)
        for query in ["aparecer", "antiga", "eliminada"] {
            XCTAssertTrue(ConversationWindow.matches(rows, query: query).isEmpty)
        }
    }

    func testPendingMarkCannotBeErasedUntilAcceptedAndNoReactionIsPending() throws {
        let pending = try snapshot([marked(4, state: 6, pending: true)])[0]
        XCTAssertEqual(pending.status, "A enviar marcação…")
        XCTAssertNil(ConversationErasure(pending))
        var reacting = marked(4)
        reacting["reaction_pending"] = true
        XCTAssertNil(ConversationErasure(try snapshot([reacting])[0]))
        for state in [0, 5, 6, 7] {
            let current = try snapshot([marked(4, state: state)])[0]
            let menu = try XCTUnwrap(ConversationErasure(current))
            XCTAssertEqual(menu.command(in: [current]), ["op": "erase_marked",
                           "id": current.id.base64EncodedString(), "direction": state == 0 ? "received" : "sent"])
            XCTAssertNil(menu.command(in: [pending]))
            XCTAssertNil(menu.command(in: [row(4, current.state, "Mensagem eliminada")]))
            XCTAssertNil(menu.retract(in: [current], at: now))
        }
        XCTAssertThrowsError(try snapshot([marked(4, pending: true)]))
        XCTAssertThrowsError(try snapshot([marked(4, state: 1)]))
        var invalid = marked(4, state: 6, pending: true)
        invalid.removeValue(forKey: "marked_deleted")
        XCTAssertThrowsError(try snapshot([invalid]))
    }

    func testStaleMenuCannotUseMatchingPlaceholderOrOtherDirection() throws {
        var original = row(5, .accepted, "Mensagem eliminada")
        original.reactions = ConversationReactions(enabled: true)
        let reaction = try XCTUnwrap(ConversationReactions.Selection(original).change(.up))
        let export = try XCTUnwrap(ConversationExport(original))
        let menu = try XCTUnwrap(ConversationErasure(original))
        let markedRow = try snapshot([marked(5, state: 5)])[0]
        let rows = [row(5, .received, original.text), markedRow]
        XCTAssertNil(export.text(in: rows))
        XCTAssertNil(reaction.command(in: rows))
        XCTAssertNil(menu.command(in: rows))
        XCTAssertNil(menu.retract(in: rows, at: now))
        var context = ConversationContext()
        XCTAssertTrue(context.select(original))
        let session = try XCTUnwrap(context.reply?.session)
        context.reconcile(in: rows)
        XCTAssertNil(context.reply)
        XCTAssertNil(context.command(text: "Rascunho", session: session, rows: rows))
        context.edit = try XCTUnwrap(ConversationEdit(original, now: now))
        context.reconcile(in: rows)
        XCTAssertNil(context.edit)
        let waitMark = ConversationErasure.Pending.mark(original.rowID)
        let waitLocal = ConversationErasure.Pending.local(original.rowID)
        XCTAssertFalse(waitMark.completed(in: [original]))
        XCTAssertTrue(waitMark.completed(in: rows))
        XCTAssertFalse(waitLocal.completed(in: rows))
        XCTAssertTrue(waitLocal.completed(in: [rows[0]]))
    }

    func testRevealValidatesUTF8LengthDirectionAndProtection() {
        for state: XauHistory.State in [.received, .accepted] {
            let id = row(6, state).rowID
            XCTAssertEqual(ConversationReveal.request(id), ["op": "reveal",
                           "id": id.bytes.base64EncodedString(), "direction": state == .received ? "received" : "sent"])
        }
        let text = "Olá 👋\nÚltima versão"
        let bytes = Data(text.utf8)
        XCTAssertEqual(ConversationReveal.decode(bytes + Data([255]), size: Int64(bytes.count)), text)
        XCTAssertNil(ConversationReveal.decode(bytes, size: 0))
        XCTAssertNil(ConversationReveal.decode(bytes, size: -10))
        XCTAssertNil(ConversationReveal.decode(bytes, size: Int64(bytes.count + 1)))
        XCTAssertNil(ConversationReveal.decode(Data([255]), size: 1))
        let large = Data(repeating: 65, count: 16_385)
        XCTAssertEqual(ConversationReveal.decode(large, size: 16_384)?.count, 16_384)
        XCTAssertNil(ConversationReveal.decode(large, size: 16_385))
        let hidden = Data("🔒 XauXat protected content. Update XauXat to unlock it.\nxauxat-code-lock:v1:x".utf8)
        XCTAssertNil(ConversationReveal.decode(hidden, size: Int64(hidden.count)))
    }

    func testLateRevelationCannotReopenHiddenBubbleOrReplaceAnotherRequest() throws {
        var exposure = ConversationReveal()
        let first = try XCTUnwrap(exposure.begin())
        XCTAssertNil(exposure.begin())
        exposure.hide()
        let second = try XCTUnwrap(exposure.begin())
        exposure.finish(first, value: "Atrasada")
        XCTAssertNil(exposure.text)
        XCTAssertEqual(exposure.loading, second)
        exposure.finish(second, value: "A pedido")
        XCTAssertEqual(exposure.text, "A pedido")
        XCTAssertNil(exposure.begin())
        exposure.hide()
        exposure.finish(second, value: "Repetida")
        XCTAssertNil(exposure.text)
        XCTAssertNil(exposure.loading)
    }
}
