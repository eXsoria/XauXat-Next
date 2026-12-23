import XCTest
@testable import XauXatNext

final class ConversationEditTests: XCTestCase {
    private let id = Data(repeating: 3, count: 16)
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func message(_ state: XauHistory.State = .delivered, text: String = "Antes") -> XauHistory.Message {
        XauHistory.Message(id: id, text: text, state: state, editableUntil: now.addingTimeInterval(60))
    }

    func testOnlyRecentAcceptedOutgoingTextAllowsEdits() {
        for state: XauHistory.State in [.received, .queued, .sending, .uncertain, .rejected] {
            XCTAssertNil(ConversationEdit(message(state), now: now))
        }
        for state: XauHistory.State in [.accepted, .delivered, .read] {
            XCTAssertNotNil(ConversationEdit(message(state), now: now))
        }
        XCTAssertFalse(message().canEdit(at: now.addingTimeInterval(60)))
        XCTAssertFalse(message().canEdit(at: now.addingTimeInterval(-86_400)))
        XCTAssertTrue(message().canEdit(at: now.addingTimeInterval(59)))
        let legacy = XauHistory.Message(id: id, text: "Antiga", state: .delivered)
        XCTAssertNil(ConversationEdit(legacy, now: now))
        for marker in ["xauxat-code-lock:v1:", "xauxat-code-lock-file:v1:"] {
            let body = "🔒 XauXat protected content. Update XauXat to unlock it.\n" + marker + "fixture"
            XCTAssertNil(ConversationEdit(message(text: body), now: now))
            XCTAssertFalse(message(text: body).displayText.contains(marker))
        }
    }

    func testProtectedTextAndFileSearchOnlyMatchTheirVisibleLabel() {
        let normal = message(text: "Mensagem normal")
        for marker in ["xauxat-code-lock:v1:", "xauxat-code-lock-file:v1:"] {
            let body = "🔒 XauXat protected content. Update XauXat to unlock it.\n" + marker + "fixture"
            var protected = message(.received, text: body)
            protected.previous = [body, "Versão visível"]
            let rows = [normal, protected]
            XCTAssertEqual(normal.displayText, normal.text)
            XCTAssertEqual(protected.displayText, "🔒 Conteúdo protegido")
            XCTAssertEqual(protected.displayText(forVersionAt: 0), protected.displayText)
            XCTAssertEqual(protected.displayText(forVersionAt: 1), "Versão visível")
            XCTAssertEqual(ConversationWindow.matches(rows, query: "").map(\.rowID), rows.map(\.rowID))
            XCTAssertEqual(ConversationWindow.matches(rows, query: "normal").map(\.rowID), [normal.rowID])
            let label = "Conteúdo protegido"
            XCTAssertEqual(ConversationWindow.matches(rows, query: label).map(\.rowID), [protected.rowID])

            let bookmark = ConversationBookmark()
            XCTAssertTrue(bookmark.openResult(normal.rowID, in: rows, query: "normal"))
            for hidden in [marker, "fixture", "unlock", "Versão visível"] {
                XCTAssertTrue(ConversationWindow.matches(rows, query: hidden).isEmpty)
                XCTAssertFalse(bookmark.openResult(protected.rowID, in: rows, query: hidden))
            }
            XCTAssertFalse(bookmark.openResult(protected.rowID, in: rows, query: ""))
            XCTAssertFalse(bookmark.openResult(normal.rowID, in: rows, query: label))
            XCTAssertEqual(bookmark.first, normal.rowID)
            XCTAssertTrue(bookmark.openResult(protected.rowID, in: rows, query: label))
            XCTAssertEqual(bookmark.opening(in: rows, unread: 0), 1)
        }
    }

    func testEditChecksDirectionContentAndTimeAgainAtSubmission() throws {
        let original = message()
        var edit = try XCTUnwrap(ConversationEdit(original, now: now))
        XCTAssertFalse(edit.canSubmit)
        XCTAssertEqual(edit.text, "Antes")
        for invalid in ["", "  \n", "Antes", String(repeating: "a", count: 13_381)] {
            edit.text = invalid
            XCTAssertNil(edit.submit(in: [original], now: now))
        }
        edit.text = "Depois 📝"
        XCTAssertNil(edit.submit(in: [message(.received)], now: now))
        XCTAssertNil(edit.submit(in: [message(text: "Alterada")], now: now))
        XCTAssertNil(edit.submit(in: [original], now: now.addingTimeInterval(60)))
        XCTAssertFalse(edit.saving)
        let rows = [message(.received), original]
        let command = try XCTUnwrap(edit.submit(in: rows, now: now))
        XCTAssertEqual(command, ["op": "edit", "id": id.base64EncodedString(),
                                 "expected": "Antes", "text": "Depois 📝"])
        XCTAssertFalse(edit.canSubmit)
        XCTAssertNil(edit.submit(in: rows, now: now))
        edit.failed()
        XCTAssertTrue(edit.canSubmit)
        XCTAssertEqual(edit.text, "Depois 📝")
        XCTAssertEqual(edit.submit(in: rows, now: now), command)
    }

    func testSnapshotSeparatesVersionHistoryFromDeliveryAndDeclinesInvalidStates() throws {
        func row(state: Int, pending: Bool, edited: Bool = true) throws -> XauHistory.Message {
            let raw: [String: Any] = [
                "id": id.base64EncodedString(), "state": state, "text": "Atual",
                "previous": ["Inicial", "Anterior"], "edited": edited, "edit_pending": pending
            ]
            let data = try JSONSerialization.data(withJSONObject: [
                "phase": "active", "link": "", "name": "Pessoa", "rows": [raw]
            ])
            let snapshot = try PairedSnapshot(data: data)
            return try XCTUnwrap(snapshot.rows.first)
        }
        let received = try row(state: 0, pending: false)
        XCTAssertTrue(received.edited)
        XCTAssertEqual(received.previous, ["Inicial", "Anterior"])
        let waiting = try row(state: 6, pending: true)
        XCTAssertEqual(waiting.state, .delivered)
        XCTAssertEqual(waiting.status, "A enviar edição…")
        XCTAssertFalse(waiting.canEdit(at: now))
        XCTAssertThrowsError(try row(state: 0, pending: true))
        XCTAssertThrowsError(try row(state: 1, pending: true))
        XCTAssertThrowsError(try row(state: 6, pending: false, edited: false))
    }

    func testTruncatedVersionsRetainEditIndicatorWithoutInventingPriorText() throws {
        for previous: [String] in [[], ["Última versão guardada"]] {
            let raw: [String: Any] = [
                "id": id.base64EncodedString(), "state": 0, "text": "Atual",
                "previous": previous, "edited": true, "previous_truncated": true
            ]
            let data = try JSONSerialization.data(withJSONObject: [
                "phase": "active", "link": "", "name": "Pessoa", "rows": [raw]
            ])
            let row = try XCTUnwrap(PairedSnapshot(data: data).rows.first)
            XCTAssertTrue(row.edited)
            XCTAssertTrue(row.previousTruncated)
            XCTAssertEqual(row.previous, previous)
        }
    }

    func testOpeningTheSameRowAgainCreatesAnIndependentComposer() throws {
        let row = message()
        var first = try XCTUnwrap(ConversationEdit(row, now: now))
        first.text = "Alteração temporária"
        let next = try XCTUnwrap(ConversationEdit(row, now: now))
        XCTAssertNotEqual(first.session, next.session)
        XCTAssertEqual(first.target, next.target)
        XCTAssertEqual(next.text, row.text)
        XCTAssertFalse(next.canSubmit)
    }

    func testReceiptWhileEditingDoesNotReplaceTheWorkingText() throws {
        var edit = try XCTUnwrap(ConversationEdit(message(.accepted), now: now))
        edit.text = "Texto em edição"
        var row = message(.delivered)
        row.editPending = true
        XCTAssertNil(edit.submit(in: [row], now: now))
        row.editPending = false
        XCTAssertEqual(edit.submit(in: [row], now: now)?["text"], "Texto em edição")
    }
}
