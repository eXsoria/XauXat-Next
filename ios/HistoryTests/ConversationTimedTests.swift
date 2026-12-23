import XCTest
@testable import XauXatNext

final class ConversationTimedTests: XCTestCase {
    private let id = Data(repeating: 1, count: 16)
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func snapshot(_ rows: [[String: Any]], allow: String? = "yes",
                          blocked: Bool = false) throws -> PairedSnapshot {
        var wire: [String: Any] = ["phase": blocked ? "blocked" : "active", "name": "Ana",
                                   "link": "", "confirmation_pending": false, "rows": rows]
        if blocked { wire["revocation_pending"] = false }
        if let allow { wire["timed_messages"] = ["allow": allow] }
        return try PairedSnapshot(data: JSONSerialization.data(withJSONObject: wire))
    }

    private func row(ttl: Int = 30, deadline: Int? = nil, sent: Bool = false) -> [String: Any] {
        let timer: [String: Any] = ["ttl": ttl, "expires_at": deadline.map { $0 as Any } ?? NSNull()]
        return ["id": id.base64EncodedString(), "state": sent ? 5 : 0,
                "created_at": 1_800_000_000, "text": "corpo inesperado", "timed": timer]
    }

    func testSnapshotDiscardsAllPresentationAndExportData() throws {
        var value = row()
        value["previous"] = ["anterior"]
        value["can_react"] = true
        value["edited"] = true
        value["editable_until"] = 1_800_000_100
        value["quote"] = ["id": id.base64EncodedString(), "outgoing": true, "version": 0]
        let reply: [String: Any] = ["id": Data(repeating: 2, count: 16).base64EncodedString(),
                                    "text": "normal", "state": 0,
                                    "quote": ["id": id.base64EncodedString(), "outgoing": false, "version": 0]]
        let rows = try snapshot([value, reply]).rows
        let timed = rows[0]
        XCTAssertTrue(timed.unopenedTimer)
        XCTAssertEqual(timed.text, "Mensagem temporária")
        XCTAssertEqual(timed.displayText, timed.text)
        XCTAssertFalse(timed.canReply)
        XCTAssertFalse(timed.edited)
        XCTAssertNil(timed.editableUntil)
        XCTAssertTrue(timed.previous.isEmpty)
        XCTAssertNil(timed.quote)
        XCTAssertFalse(timed.reactions.enabled)
        XCTAssertNil(ConversationExport(timed))
        XCTAssertNil(ConversationExport(rows[1], part: .quote))
        XCTAssertEqual(rows[1].quote?.displayText, "Mensagem indisponível")
        XCTAssertNil(rows[1].quote?.target)
        let bookmark = ConversationBookmark()
        XCTAssertFalse(bookmark.openQuote(from: rows[1].rowID, target: timed.rowID, in: rows))
        for search in ["corpo", "anterior", "temporária"] {
            XCTAssertTrue(ConversationWindow.matches(rows, query: search).isEmpty)
            XCTAssertFalse(bookmark.openResult(timed.rowID, in: rows, query: search))
        }
    }

    func testUnreadOpeningStartsAtTheEarliestUnopenedTimedOrOrdinaryRow() throws {
        let pending = try XCTUnwrap(snapshot([row()]).rows.first)
        let opened = try XCTUnwrap(snapshot([row(deadline: 1_800_000_030)]).rows.first)
        let other = XauHistory.Message(id: Data(repeating: 3, count: 16), text: "outra", state: .received)
        let tail = XauHistory.Message(id: Data(repeating: 4, count: 16), text: "última", state: .received)
        let bookmark = ConversationBookmark()
        XCTAssertEqual(bookmark.opening(in: [other, pending, tail], unread: 2), 1)
        XCTAssertEqual(bookmark.opening(in: [other, pending, tail], unread: 3), 0)
        XCTAssertEqual(bookmark.opening(in: [other, pending, tail], unread: 1), 1)
        XCTAssertEqual(bookmark.opening(in: [other, opened, tail], unread: 1), 2)
        XCTAssertNil(bookmark.opening(in: [other, opened, tail], unread: 0))
    }

    func testMetadataScopesByDirectionAndPreservesBlockedDeadlines() throws {
        let values = [row(deadline: 1_800_000_030, sent: true), row(deadline: 1_800_000_020)]
        for blocked in [true, false] {
            let view = try snapshot(values, blocked: blocked)
            XCTAssertEqual(view.nextExpiry, now.addingTimeInterval(20))
            XCTAssertNil(view.withoutMessages().nextExpiry)
            let sent = view.rows[0]
            XCTAssertNotEqual(sent.rowID, view.rows[1].rowID)
            XCTAssertEqual(ConversationTimed.request(sent.rowID)["direction"], "sent")
            XCTAssertEqual(ConversationTimed.request(view.rows[1].rowID), [
                "op": "open_timed", "direction": "received", "id": id.base64EncodedString()
            ])
            XCTAssertEqual(sent.disconnected, blocked)
            XCTAssertFalse(sent.canEdit(at: now))
            XCTAssertNil(ConversationEdit(sent, now: now))
            XCTAssertFalse(sent.canReply)
            let erase = try XCTUnwrap(ConversationErasure(sent))
            XCTAssertFalse(erase.canMarkForEveryone(at: now))
            XCTAssertNil(erase.retract(in: view.rows, at: now))
            XCTAssertEqual(erase.command(in: view.rows)?["expected"], ConversationTimed.placeholder)
        }
        XCTAssertThrowsError(try snapshot([row(sent: true)]))
        XCTAssertThrowsError(try snapshot([row(ttl: 0)]))
        XCTAssertThrowsError(try snapshot([row(ttl: Int(Int32.max) + 1)]))
        XCTAssertThrowsError(try snapshot([row(deadline: 0)]))
        XCTAssertThrowsError(try snapshot([row(), row()]))
    }

    func testSelectionCannotSwitchContactDraftOrFallbackToNormalText() throws {
        let owner = ConversationBookmark()
        let request = try XCTUnwrap(ConversationTimed.Selection(route: UUID(), bookmark: owner, text: "olá"))
        let active = try snapshot([])
        XCTAssertEqual(request.command(seconds: 30, text: "olá", snapshot: active, bookmark: owner),
                       ["op": "timed", "text": "olá", "ttl": "30"])
        for policy in [nil, "no", "unknown", "invalid"] as [String?] {
            XCTAssertNil(request.command(seconds: 30, text: "olá", snapshot: try snapshot([], allow: policy),
                                         bookmark: owner))
        }
        XCTAssertNil(request.command(seconds: 30, text: "olá", snapshot: try snapshot([], blocked: true),
                                     bookmark: owner))
        XCTAssertNil(request.command(seconds: 30, text: "outra", snapshot: active, bookmark: owner))
        XCTAssertNil(request.command(seconds: 30, text: "olá", snapshot: active, bookmark: ConversationBookmark()))
        XCTAssertNil(request.command(seconds: 0, text: "olá", snapshot: active, bookmark: owner))
        XCTAssertNil(request.command(seconds: Int(Int32.max) + 1, text: "olá", snapshot: active, bookmark: owner))
        XCTAssertNil(ConversationTimed.Selection(route: UUID(), bookmark: owner, text: "  "))
    }

    func testReadOutputIsBoundedAndCannotExtendTheDeadlineOrRevealACodeLock() throws {
        let timer = try XCTUnwrap(snapshot([row(deadline: 1_800_000_030)]).rows.first?.timed)
        func decode(_ text: String, expiresAt: Int = 1_800_000_030, at date: Date? = nil) throws -> String {
            let data = try JSONSerialization.data(withJSONObject: ["text": text, "expires_at": expiresAt])
            return try timer.decode(data, size: Int64(data.count), now: date ?? now).text
        }
        XCTAssertEqual(try decode("olá"), "olá")
        XCTAssertThrowsError(try decode("olá", expiresAt: 1_800_000_031))
        XCTAssertThrowsError(try decode("olá", at: now.addingTimeInterval(30)))
        XCTAssertThrowsError(try decode(""))
        XCTAssertThrowsError(try decode(String(repeating: "a", count: 16_385)))
        XCTAssertThrowsError(try timer.decode(Data([1, 2]), size: 3, now: now))
        XCTAssertThrowsError(try timer.decode(Data(), size: -1, now: now))
        for marker in ["xauxat-code-lock:v1:", "xauxat-code-lock-file:v1:"] {
            let code = "🔒 XauXat protected content. Update XauXat to unlock it.\n" + marker + "fixture"
            XCTAssertThrowsError(try decode(code))
            XCTAssertNil(ConversationTimed.Selection(route: UUID(), bookmark: ConversationBookmark(), text: code))
        }
    }

    func testViewportRejectsPrefetchAndRevokesQueuedReads() throws {
        XCTAssertFalse(ConversationTimed.visible(minY: -120, maxY: -1, height: 100))
        XCTAssertFalse(ConversationTimed.visible(minY: 99, maxY: 120, height: 100))
        XCTAssertFalse(ConversationTimed.visible(minY: 0, maxY: 0, height: 100))
        XCTAssertFalse(ConversationTimed.visible(minY: -10, maxY: 10, height: 0))
        XCTAssertTrue(ConversationTimed.visible(minY: -400, maxY: 120, height: 100))
        XCTAssertTrue(ConversationTimed.visible(minY: 12, maxY: 48, height: 100))
        let permit = ConversationTimed.ReadPermit()
        XCTAssertNoThrow(try permit.check())
        permit.cancel()
        XCTAssertThrowsError(try permit.check())
    }

    func testExposureForgetsHiddenTextAndRejectsLateOrExpiredResults() throws {
        let timer = try XCTUnwrap(snapshot([row()]).rows.first?.timed)
        var exposure = ConversationTimed.Exposure()
        let result = ConversationTimed.Opened(text: "apenas aqui", expiresAt: now.addingTimeInterval(30))
        let old = exposure.begin()
        exposure.hide()
        XCTAssertTrue(old.isCancelled)
        let latest = exposure.begin()
        exposure.finish(old, result, at: now)
        XCTAssertNil(exposure.text(for: timer, at: now))
        exposure.finish(latest, result, at: now)
        XCTAssertEqual(exposure.text(for: timer, at: now), result.text)
        XCTAssertEqual(exposure.deadline, result.expiresAt)
        XCTAssertNil(exposure.text(for: timer, at: now.addingTimeInterval(-1)))
        XCTAssertNil(exposure.text(for: timer, at: result.expiresAt))
        exposure.hide()
        XCTAssertNil(exposure.deadline)
        XCTAssertNil(exposure.text(for: timer, at: now))
        let expired = exposure.begin()
        exposure.finish(expired, result, at: result.expiresAt)
        XCTAssertNil(exposure.deadline)
    }

    func testCustomTimePickerMapsTheOriginalUnits() {
        for unit in TimedUnit.allCases {
            let duration = unit.maximum * unit.rawValue
            let selected = TimedUnit.components(duration)
            XCTAssertEqual(selected.unit.rawValue * selected.count, duration)
            XCTAssertTrue(ConversationTimed.valid(duration))
        }
        XCTAssertEqual(TimedUnit.components(0).unit, .minute)
        XCTAssertEqual(TimedUnit.components(0).count, 5)
        XCTAssertEqual(TimedUnit.components(Int.max).count, 5)
        XCTAssertEqual(TimedUnit.components(121).count, 121)
        XCTAssertEqual(TimedUnit.second.choices(suggestion: 121), Array(1...121))
        XCTAssertEqual(TimedUnit.minute.choices(suggestion: 121), Array(1...120))
        XCTAssertEqual(TimedUnit.second.choices(suggestion: Int(Int32.max)).last, Int(Int32.max))
        XCTAssertEqual(TimedUnit.duration(121), "121 segundos")
        XCTAssertEqual(TimedUnit.duration(60), "1 minuto")
        XCTAssertEqual(TimedUnit.duration(300, compact: true), "5min")
        XCTAssertEqual(TimedUnit.components(2_592_000).unit, .month)
    }
}
