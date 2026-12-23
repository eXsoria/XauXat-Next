import Foundation
import XCTest
@testable import XauXatNext

final class ConversationLiveTests: XCTestCase {
    typealias Row = XauHistory.Message
    let id = Data(repeating: 3, count: 16)
    let route = UUID()
    let bookmark = ConversationBookmark()

    func testLockRestoresOnlyADraftStillWaitingForTheLocalQueue() throws {
        for handedOff in [false, true] {
            let permit = ConversationLive.Permit()
            var input = ConversationInput(text: "Rascunho")
            XCTAssertNotNil(input.submit())
            if handedOff { try permit.begin() }
            if permit.revoke() { _ = input.takeSubmission() }
            XCTAssertEqual(input.cancelUndispatched(), !handedOff)
            XCTAssertEqual(input.text, handedOff ? "" : "Rascunho")
            XCTAssertThrowsError(try permit.begin())
        }
    }

    func testLiveStartsOnlyWithAnOfferAndCoalescesWordsAndDeliveries() throws {
        let offer = try XCTUnwrap(ConversationLive.Offer(route: route, bookmark: bookmark, draft: "", rows: []))
        var editor = ConversationLive(offer)
        XCTAssertNil(try editor.command(.update, rows: []))
        editor.text = "Olá tu"
        XCTAssertEqual(try editor.command(.update, rows: []), ["op":"live_start", "text":"Olá "])
        var original = Row(id: id, text: "Olá ", state: .queued, live: true)
        XCTAssertTrue(editor.accept("Olá ", rows: [original]))
        XCTAssertNil(try editor.command(.update, rows: [original]))
        original = Row(id: id, text: "Olá ", state: .delivered, live: true)
        let next = ["op":"live_update", "id":id.base64EncodedString(), "text":"Olá tu", "expected":"Olá "]
        XCTAssertEqual(try editor.command(.update, rows: [original]), next)
        let pending = Row(id: id, text: "Olá tu", state: .delivered, live: true, editPending: true)
        XCTAssertTrue(editor.accept("Olá tu", rows: [pending]))
        XCTAssertNil(try editor.command(.update, rows: [pending]))
        XCTAssertEqual(try editor.command(.finish, rows: [pending]),
                       ["op":"live_finish", "id":id.base64EncodedString(), "text":"Olá tu", "expected":"Olá tu"])
        XCTAssertThrowsError(try editor.command(.cancel, rows: [original]))
        XCTAssertThrowsError(try editor.command(.update, rows: []))
        editor.permit.revoke()
        XCTAssertThrowsError(try editor.command(.finish, rows: [pending]))
    }

    func testResumeKeepsNormalDraftAndIncomingLiveSeparate() throws {
        let sent = Row(id: id, text: "Um", state: .uncertain, live: true)
        let received = Row(id: id, text: "Dois", state: .received, live: true)
        let rows = [received, sent]
        let offer = try XCTUnwrap(ConversationLive.Offer(route: route, bookmark: bookmark, draft: "Rascunho", rows: rows))
        var editor = ConversationLive(offer)
        XCTAssertNil(editor.sourceDraft)
        XCTAssertEqual(editor.text, "Um")
        XCTAssertNil(try editor.command(.update, rows: rows))
        XCTAssertEqual(try editor.command(.cancel, rows: rows),
                       ["op":"live_cancel", "id":id.base64EncodedString(), "expected":"Um"])
        XCTAssertEqual(try editor.command(.cancel, rows: rows, fullDelete: true)?["full_delete"], "yes")
        XCTAssertFalse(received.canReply)
        XCTAssertNil(ConversationExport(received))
        XCTAssertNil(ConversationErasure(sent))
        let other = try XCTUnwrap(ConversationLive.Offer(route: UUID(), bookmark: bookmark, draft: "Rascunho", rows: rows))
        XCTAssertFalse(offer.matches(other))
        let envelope = "🔒 XauXat protected content. Update XauXat to unlock it.\nxauxat-code-lock:v1:x"
        XCTAssertNil(ConversationLive.Offer(route: route, bookmark: bookmark, draft: envelope, rows: [received]))
        editor.text = envelope
        XCTAssertThrowsError(try editor.command(.finish, rows: rows))
    }

    func testPendingConclusionRequiresAnExplicitEngineMarker() throws {
        func decode(_ fields: [String: Any]) throws -> Row {
            var row: [String: Any] = ["id": id.base64EncodedString(), "state": 3, "text": "Fim"]
            row.merge(fields) { _, value in value }
            let data = try JSONSerialization.data(withJSONObject: [
                "phase": "active", "link": "", "name": "Pessoa", "rows": [row]
            ])
            let snapshot = try PairedSnapshot(data: data)
            return try XCTUnwrap(snapshot.rows.first)
        }
        XCTAssertThrowsError(try decode(["edit_pending": true]))
        let last = try decode(["live_finishing": true, "edit_pending": true])
        XCTAssertTrue(last.liveFinishing)
        XCTAssertFalse(last.live)
        XCTAssertFalse(last.edited)
        XCTAssertThrowsError(try decode(["marked_deleted": true, "delete_pending": true]))
        let deleted = try decode(["live_cancelling": true, "marked_deleted": true, "delete_pending": true])
        XCTAssertTrue(deleted.markedDeleted)
        XCTAssertNotEqual(deleted.text, "Fim")
    }
}
