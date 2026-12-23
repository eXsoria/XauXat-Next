import XCTest
@testable import XauXatNext

final class ConversationReplyTests: XCTestCase {
    typealias Row = XauHistory.Message
    typealias JSON = [String: Any]

    private func id(_ value: UInt8) -> Data { Data(repeating: value, count: 16) }

    private func raw(_ value: UInt8, _ text: String, sent: Bool = false) -> JSON {
        ["id": id(value).base64EncodedString(), "state": sent ? 6 : 0, "text": text]
    }

    private func reply(_ value: UInt8, to target: UInt8, sent: Bool, version: Any) -> JSON {
        var wire = raw(value, "Resposta")
        wire["quote"] = [
            "id": id(target).base64EncodedString(), "outgoing": sent, "version": version,
            "text": "Nunca confiar neste texto"
        ] as JSON
        return wire
    }

    private func snapshot(_ rows: [JSON]) throws -> [Row] {
        let data = try JSONSerialization.data(withJSONObject: [
            "phase": "active", "link": "", "name": "Pessoa", "rows": rows
        ])
        return try PairedSnapshot(data: data).rows
    }

    func testReplyFromFileAndTextKeepDirectionAndExactTarget() throws {
        let text = raw(1, "Pergunta", sent: true)
        var image = reply(2, to: 1, sent: true, version: 0)
        image["attachment"] = ["name": "a.jpg", "size": 6, "kind": "image",
                               "ready": true, "cancelled": false] as JSON
        let rows = try snapshot([text, image, reply(3, to: 2, sent: false, version: 0)])
        XCTAssertEqual(rows[1].quote?.target, rows[0].rowID)
        XCTAssertEqual(rows[2].quote?.target, rows[1].rowID)
        XCTAssertEqual(rows[2].quote?.displayText, "Resposta")
        var context = ConversationContext()
        XCTAssertTrue(context.select(rows[0]))
        let reference = try XCTUnwrap(context.reply)
        XCTAssertEqual(reference.attachmentReference(in: rows),
                       ["id": id(1).base64EncodedString(), "direction": "sent", "expected": "Pergunta"])
        XCTAssertNil(reference.attachmentReference(in: try snapshot([raw(1, "Outra", sent: true)])))
        XCTAssertTrue(context.select(rows[1]))
        XCTAssertNil(context.reply?.attachmentReference(in: rows))
        let command = context.command(text: "Sim", session: context.reply?.session, rows: rows)
        XCTAssertEqual(command?["direction"], "received")
        XCTAssertEqual(command?["expected"], "Resposta")
    }

    func testPrivatePendingAndCancelledAttachmentsCannotBeQuoted() throws {
        for extra in [["mode": "view_once"] as JSON, ["ready": false], ["cancelled": true]] {
            var file = raw(1, "legenda")
            var meta: JSON = ["name": "a.jpg", "kind": "image", "size": 42, "ready": true, "cancelled": false]
            meta.merge(extra) { _, value in value }
            file["attachment"] = meta
            let rows = try snapshot([file, reply(2, to: 1, sent: false, version: 0)])
            XCTAssertFalse(rows[0].canReply)
            XCTAssertNil(rows[1].quote?.target)
            XCTAssertEqual(rows[1].quote?.displayText, "Mensagem indisponível")
        }
    }

    func testForwardedRowsKeepTheMarkerAndCannotBecomeEditable() throws {
        var copied = raw(1, "cópia", sent: true)
        copied["forwarded"] = true
        let rows = try snapshot([copied, raw(2, "texto")])
        XCTAssertTrue(rows[0].forwarded)
        XCTAssertFalse(rows[1].forwarded)
        XCTAssertTrue(rows[0].canReply)
        var stale = rows[0]
        stale.editableUntil = Date().addingTimeInterval(60)
        XCTAssertFalse(stale.canEdit())
        copied["editable_until"] = 100
        XCTAssertThrowsError(try snapshot([copied]))
        copied["editable_until"] = nil
        copied["marked_deleted"] = true
        let hidden = try snapshot([copied])[0]
        XCTAssertFalse(hidden.forwarded)
        XCTAssertNil(ConversationExport(hidden))
        var quoted = reply(2, to: 1, sent: true, version: 0)
        quoted["forwarded"] = true
        XCTAssertThrowsError(try snapshot([quoted]))
    }

    func testReplyDisambiguatesDirectionAndRechecksTheSelectedVersion() throws {
        let rows = [Row(id: id(1), text: "Café", state: .received),
                    Row(id: id(1), text: "Minha", state: .accepted)]
        var context = ConversationContext()
        let draft = ConversationInput(text: "Rascunho")
        XCTAssertTrue(context.select(rows[0]))
        let first = try XCTUnwrap(context.reply)
        XCTAssertEqual(context.command(text: draft.text, session: first.session, rows: rows),
                       ["op": "reply", "text": draft.text, "id": id(1).base64EncodedString(),
                        "direction": "received", "expected": "Café"])
        let changed = Row(id: id(1), text: "Cafe\u{301}", state: .received)
        XCTAssertFalse(first.valid(in: [changed]))
        XCTAssertNil(context.command(text: draft.text, session: first.session, rows: [rows[1]]))
        XCTAssertTrue(context.select(rows[1]))
        context.cancel(first.session)
        let next = try XCTUnwrap(context.reply)
        XCTAssertNil(context.command(text: draft.text, session: first.session, rows: rows))
        XCTAssertNil(context.command(text: draft.text, session: nil, rows: rows))
        let sent = try XCTUnwrap(context.command(text: draft.text, session: next.session, rows: rows))
        XCTAssertEqual(sent["direction"], "sent")
        XCTAssertEqual(sent["expected"], "Minha")
        context.cancel(next.session)
        XCTAssertNil(context.command(text: draft.text, session: next.session, rows: rows))
        XCTAssertEqual(context.command(text: draft.text, session: nil, rows: rows),
                       ["op": "enqueue", "text": "Rascunho"])
    }

    func testEditingNeverRevivesAReplyAndFailureDoesNotLoseTheDraft() throws {
        let row = Row(id: id(2), text: "Original", state: .delivered,
                      editableUntil: Date().addingTimeInterval(60))
        var input = ConversationInput(text: "Rascunho")
        var context = ConversationContext()
        XCTAssertTrue(context.select(row))
        let session = try XCTUnwrap(context.reply?.session)
        XCTAssertNotNil(input.submit())
        let submitted = try XCTUnwrap(input.takeSubmission())
        XCTAssertEqual(context.command(text: submitted, session: session, rows: [row])?["op"], "reply")
        input.complete(rejecting: submitted)
        XCTAssertEqual(input.text, "Rascunho")
        context.edit = try XCTUnwrap(ConversationEdit(row))
        XCTAssertNil(context.reply)
        XCTAssertFalse(context.select(row))
        XCTAssertNil(context.command(text: input.text, session: nil, rows: [row]))
        context.edit = nil
        XCTAssertNil(context.command(text: input.text, session: session, rows: [row]))
        XCTAssertEqual(context.command(text: input.text, session: nil, rows: [row]),
                       ["op": "enqueue", "text": "Rascunho"])
        XCTAssertTrue(context.select(row))
        context = ConversationContext()
        XCTAssertNil(context.reply)
        XCTAssertNil(context.edit)
    }

    func testAllowedStatesAndProtectedEnvelopes() throws {
        for state: XauHistory.State in [.received, .accepted, .delivered, .read] {
            XCTAssertTrue(Row(id: id(1), text: "Mensagem", state: state).canReply)
        }
        for state: XauHistory.State in [.queued, .sending, .uncertain, .rejected] {
            XCTAssertFalse(Row(id: id(1), text: "Mensagem", state: state).canReply)
        }
        XCTAssertFalse(Row(id: id(1), text: "Mensagem", state: .delivered, editPending: true).canReply)
        for marker in ["xauxat-code-lock:v1:", "xauxat-code-lock-file:v1:"] {
            let body = "🔒 XauXat protected content. Update XauXat to unlock it.\n" + marker + "fixture"
            var prior = raw(3, "Editada")
            prior["edited"] = true
            prior["previous"] = [body]
            let rows = try snapshot([
                raw(1, body), reply(2, to: 1, sent: false, version: 0),
                prior, reply(4, to: 3, sent: false, version: 1)
            ])
            var context = ConversationContext()
            XCTAssertFalse(context.select(rows[0]))
            for index in [1, 3] {
                let quote = try XCTUnwrap(rows[index].quote)
                XCTAssertNil(quote.target)
                XCTAssertEqual(quote.displayText, "🔒 Conteúdo protegido")
            }
        }
    }

    func testOnlyVerifiedLocalVersionsInCommitOrderProduceNavigableQuotes() throws {
        var sent = raw(1, "Atual", sent: true)
        sent["created_at"] = 1_800_000_000
        sent["edited"] = true
        sent["previous"] = (1...16).map { "Versão \($0)" }
        let rows = try snapshot([
            raw(1, "Recebida"), sent,
            reply(2, to: 1, sent: false, version: 0), reply(3, to: 1, sent: true, version: 0),
            reply(4, to: 1, sent: true, version: 1), reply(5, to: 1, sent: true, version: 16),
            reply(6, to: 1, sent: true, version: NSNull()), reply(7, to: 1, sent: true, version: 17),
            reply(8, to: 1, sent: false, version: 1), reply(9, to: 10, sent: false, version: 0),
            reply(10, to: 10, sent: false, version: 0), reply(11, to: 99, sent: false, version: 0)
        ])
        XCTAssertNil(rows[0].quote)
        XCTAssertNil(rows[0].createdAt)
        XCTAssertEqual(rows[1].createdAt, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(rows[2].quote?.target, rows[0].rowID)
        XCTAssertEqual(rows[2].quote?.displayText, "Recebida")
        XCTAssertEqual(rows[3].quote?.target, rows[1].rowID)
        XCTAssertEqual(rows[3].quote?.displayText, "Atual")
        XCTAssertEqual(rows[4].quote?.displayText, "Versão 1")
        XCTAssertEqual(rows[5].quote?.displayText, "Versão 16")
        for row in rows.dropFirst(6) {
            XCTAssertNotNil(row.quote)
            XCTAssertNil(row.quote?.target)
            XCTAssertEqual(row.quote?.displayText, "Mensagem indisponível")
        }
    }

    func testJumpReopensOlderPageAndRejectsLateOrUnverifiedSelection() throws {
        var wire = [raw(1, "Original", sent: true)] + (2...100).map { raw(UInt8($0), "Outra") }
        wire.append(reply(101, to: 1, sent: true, version: 0))
        let rows = try snapshot(wire)
        let bookmark = ConversationBookmark()
        let source = rows[100].rowID
        let target = rows[0].rowID
        XCTAssertFalse(ConversationWindow(count: rows.count).rows(in: rows).indices.contains(0))
        XCTAssertFalse(bookmark.openQuote(from: source, target: rows[1].rowID, in: rows))
        XCTAssertTrue(bookmark.openQuote(from: source, target: target, in: rows))
        let index = try XCTUnwrap(bookmark.opening(in: rows, unread: 2))
        XCTAssertEqual(index, 0)
        XCTAssertTrue(ConversationWindow(count: rows.count, openingAt: index).rows(in: rows).indices.contains(index))
        wire[100] = reply(101, to: 1, sent: true, version: NSNull())
        let latest = try snapshot(wire)
        XCTAssertFalse(bookmark.openQuote(from: source, target: target, in: latest))
        XCTAssertFalse(bookmark.openQuote(from: source, target: target, in: Array(rows.dropFirst())))
    }

    func testSwipeRejectsVerticalScrollAndWrongDirection() {
        for outgoing in [false, true] {
            let sign: CGFloat = outgoing ? -1 : 1
            XCTAssertTrue(ReplySwipe.activates(CGSize(width: 60 * sign, height: 8), outgoing: outgoing))
            XCTAssertFalse(ReplySwipe.activates(CGSize(width: 58 * sign, height: 0), outgoing: outgoing))
            XCTAssertFalse(ReplySwipe.activates(CGSize(width: -90 * sign, height: 0), outgoing: outgoing))
            XCTAssertFalse(ReplySwipe.activates(CGSize(width: 90 * sign, height: 80), outgoing: outgoing))
            XCTAssertEqual(ReplySwipe.offset(CGSize(width: 120 * sign, height: 0), outgoing: outgoing), 56 * sign)
        }
    }
}
