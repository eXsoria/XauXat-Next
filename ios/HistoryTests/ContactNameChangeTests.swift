import XCTest
@testable import XauXatNext

final class ContactNameChangeTests: XCTestCase {
    private typealias Object = [String: Any]

    private func key(_ n: Int, bytes: Int = 16) -> String {
        Data(repeating: UInt8(n), count: bytes).base64EncodedString()
    }

    private func event(_ n: Int, _ from: String, _ to: String, after: Int = 0, at: Int? = nil) -> Object {
        ["id": key(n), "from_name": from, "to_name": to, "after_rows": after,
         "created_at": at.map { $0 as Any } ?? NSNull()]
    }

    private func row(_ n: Int, sent: Bool = false) -> Object {
        ["id": key(n), "text": "texto \(n)", "state": sent ? 6 : 0]
    }

    private func view(_ changes: [Object]? = nil, rows: [Object] = [], name: String? = nil,
                      phase: String = "active", fields: Object = [:]) throws -> PairedSnapshot {
        let current = name ?? (changes?.last?["to_name"] as? String) ?? "Ana"
        var wire: Object = ["phase": phase, "link": "", "name": current,
                            "rows": rows, "confirmation_pending": false]
        if let changes { wire["name_changes"] = changes }
        if phase == "blocked" { wire["revocation_pending"] = false }
        wire.merge(fields) { _, value in value }
        return try PairedSnapshot(data: JSONSerialization.data(withJSONObject: wire))
    }

    func testNoticesKeepReceiptOrderAndNeverBecomeMessageTargetsOrSearchHits() throws {
        let events = [event(1, "Eva", "Maria", at: 1_800_000_000),
                      event(2, "Maria", "Ana", after: 1, at: 1_700_000_000),
                      event(3, "Ana", "Marina", after: 1),
                      event(4, "Marina", "Inês", after: 2, at: 1_700_000_000)]
        let snapshot = try view(events, rows: [row(1), row(1, sent: true)])
        let rows = snapshot.rows, changes = snapshot.nameChanges
        let entries = ConversationEntry.ordered(rows, changes: changes)
        XCTAssertEqual(entries.map(\.id), [.rename(changes[0].id), .text(rows[0].rowID),
                                          .rename(changes[1].id), .rename(changes[2].id),
                                          .text(rows[1].rowID), .rename(changes[3].id)])
        XCTAssertEqual(Set(entries.map(\.id)).count, 6)
        XCTAssertEqual(entries.compactMap { $0.message?.rowID }, rows.map(\.rowID))
        XCTAssertEqual(changes[0].createdAt, Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertNil(changes[2].createdAt)
        XCTAssertEqual(snapshot.contactName, "Inês")
        XCTAssertFalse(snapshot.matchesContactName("Maria", contacts: true))
        XCTAssertTrue(ConversationEntry.ordered(rows, changes: changes, query: "Maria").isEmpty)
        XCTAssertEqual(ConversationEntry.ordered(rows, changes: changes, query: "TEXTO").map(\.id),
                       rows.map { .text($0.rowID) })
        let bookmark = ConversationBookmark()
        XCTAssertEqual(bookmark.opening(entries: entries, unread: 1), 1)
        XCTAssertNil(bookmark.opening(entries: entries, unread: 2))
        XCTAssertTrue(bookmark.openResult(rows[1].rowID, in: rows, query: "texto"))
        XCTAssertEqual(bookmark.opening(entries: entries, unread: 1), 4)
    }

    func testOnlyTheVisibleEndOfTheMessagesCanAdvanceReadState() throws {
        let snapshot = try view([event(1, "Ana", "Eva", after: 2)], rows: [row(2), row(1)])
        let entries = ConversationEntry.ordered(snapshot.rows, changes: snapshot.nameChanges)
        let tail = ConversationReadMarker.Tail(session: UUID(), incoming: snapshot.rows[1].id)
        let last = snapshot.rows[1].rowID
        XCTAssertNil(entries[0].id.visibleTail(tail, last: last, end: 100, height: 200))
        XCTAssertNil(entries[1].id.visibleTail(tail, last: last, end: 201, height: 200))
        XCTAssertEqual(entries[1].id.visibleTail(tail, last: last, end: 200, height: 200), tail)
        XCTAssertNil(entries[2].id.visibleTail(tail, last: last, end: 199, height: 200))
        XCTAssertNil(entries[2].id.visibleTail(tail, last: nil, end: 199, height: 200))
    }

    func testPaginationCanRestoreAndEvictANoticeEvenWhenThereAreNoMessages() throws {
        let events = (0...64).map { event($0, "Nome \($0)", "Nome \($0 + 1)") }
        let old = try view(Array(events.dropLast()))
        let entries = ConversationEntry.ordered([], changes: old.nameChanges)
        let bookmark = ConversationBookmark()
        XCTAssertNil(bookmark.opening(entries: entries, unread: 1))
        var window = ConversationWindow(count: entries.count)
        XCTAssertEqual(window.rows(in: entries).count, 48)
        var position = ConversationViewport(entry: entries[1].id, minY: 41, maxY: 62, height: 300)
        position.combine(.init(entry: entries[0].id, minY: -10, maxY: 40, height: 300))
        bookmark.record(entry: position.firstEntry, atEnd: false, covered: false)
        bookmark.record(entry: entries.last?.id, atEnd: true, covered: true)
        XCTAssertNil(bookmark.first)
        XCTAssertEqual(bookmark.opening(entries: entries, unread: 0), 0)
        window.setAtEnd(false, covered: false)
        XCTAssertEqual(bookmark.visible(entries: entries, window: window).count, 64)
        window.showEarlier()
        XCTAssertEqual(window.rows(in: entries).first?.id, entries[0].id)
        let next = try view(Array(events.dropFirst()))
        bookmark.reconcile(from: [], to: [], oldChanges: old.nameChanges, changes: next.nameChanges)
        XCTAssertEqual(bookmark.firstEntry, entries[1].id)
        bookmark.reconcile(from: [], to: [], oldChanges: next.nameChanges, changes: [])
        XCTAssertNil(bookmark.firstEntry)
        XCTAssertThrowsError(try view(events))
    }

    func testErasingAMessageRepositionsSurvivingNoticesWithoutRecoveringText() throws {
        let old = try view([event(1, "Ana", "Eva", after: 1)], rows: [row(1), row(2)])
        let new = try view([event(1, "Ana", "Eva")], rows: [row(2)])
        let bookmark = ConversationBookmark()
        bookmark.record(old.rows[0].rowID, atEnd: false, covered: false)
        bookmark.reconcile(from: old.rows, to: new.rows, oldChanges: old.nameChanges, changes: new.nameChanges)
        let entries = ConversationEntry.ordered(new.rows, changes: new.nameChanges)
        XCTAssertEqual(bookmark.firstEntry, .rename(old.nameChanges[0].id))
        XCTAssertEqual(bookmark.opening(entries: entries, unread: 1), 0)
        XCTAssertEqual(entries.compactMap { $0.message?.text }, ["texto 2"])
    }

    func testOpeningAHitOrAnUnreadMessageAccountsForEachPageBoundary() throws {
        let rows = (0..<120).map { row($0, sent: $0 % 2 == 0) }
        let events = [event(1, "A", "B"), event(2, "B", "C", after: 47),
                      event(3, "C", "D", after: 47), event(4, "D", "E", after: 95),
                      event(5, "E", "F", after: 120)]
        let snapshot = try view(events, rows: rows)
        let entries = ConversationEntry.ordered(snapshot.rows, changes: snapshot.nameChanges)
        let bookmark = ConversationBookmark()
        let first = try XCTUnwrap(bookmark.opening(entries: entries, unread: 37))
        XCTAssertEqual(first, 50)
        XCTAssertEqual(entries[first].message?.rowID, snapshot.rows[47].rowID)
        let window = ConversationWindow(count: entries.count, openingAt: first)
        XCTAssertEqual(bookmark.visible(entries: entries, window: window)[first].id, entries[first].id)
        for index in snapshot.rows.indices {
            let id = snapshot.rows[index].rowID
            XCTAssertTrue(bookmark.openResult(id, in: snapshot.rows, query: "texto \(index)"))
            let target = try XCTUnwrap(bookmark.opening(entries: entries, unread: 60))
            XCTAssertEqual(entries[target].id, .text(id))
        }
    }

    func testClearTokenWithNoticesOnlyPreservesDeletionAndRejectsStaleConsent() throws {
        let events = [event(1, "Ana", "Eva")]
        let scope = ConversationLock.Scope(owner: UUID(), identity: .init(
            environment: UUID(), profile: UUID(), conversation: UUID()))
        let session = UUID(), bookmark = ConversationBookmark()
        func select(_ snapshot: PairedSnapshot, _ purpose: ConversationClear.Purpose = .history) -> ConversationClear? {
            ConversationClear(scope: scope, session: session, bookmark: ObjectIdentifier(bookmark),
                              protection: .init(), snapshot: snapshot, purpose: purpose)
        }
        let token = key(1, bytes: 32)
        for (phase, hidden) in [("active", false), ("active", true), ("blocked", false)] {
            let snapshot = try view(events, phase: phase, fields: ["clear_token": token, "chat_deleted": hidden])
            XCTAssertFalse(snapshot.isHistoryEmpty)
            XCTAssertTrue(snapshot.rows.isEmpty)
            XCTAssertEqual(snapshot.listedInChats(locked: false), !hidden)
            let request = try XCTUnwrap(select(snapshot))
            XCTAssertEqual(request.command(matching: select(snapshot)), ["op": "clear_history", "expected": token])
            XCTAssertNil(select(snapshot, .chat))
            let changed = try view(events + [event(2, "Eva", "Lia")], phase: phase,
                                   fields: ["clear_token": key(2, bytes: 32), "chat_deleted": hidden])
            XCTAssertNil(request.command(matching: select(changed)))
            let cleared = try view(name: "Eva", phase: phase, fields: ["chat_deleted": hidden])
            XCTAssertTrue(cleared.isHistoryEmpty)
            XCTAssertNil(select(cleared))
            XCTAssertEqual(cleared.listedInChats(locked: false), !hidden)
        }
        XCTAssertNil(select(try view(events)))
        XCTAssertThrowsError(try view([], fields: ["clear_token": token]))
        XCTAssertThrowsError(try view(events, rows: [row(2)], fields: ["chat_deleted": true]))
        XCTAssertThrowsError(try view(events, fields: ["chat_deleted": true, "delete_token": token]))
        XCTAssertThrowsError(try view(events, phase: "blocked", fields: ["chat_deleted": true]))
    }

    func testAliasKeepsItsPriorityWhileLockedHistoryRemovesPreviousNames() throws {
        let fields: Object = ["local_alias": "Irmã", "clear_token": key(1, bytes: 32)]
        let original = try view(name: "Nome antigo", fields: ["local_alias": "Irmã"])
        var protection = ConversationProtection(stamp: .init(id: UUID(), method: .appPIN))
        protection.open(UUID(), snapshot: original)
        let full = try view([event(2, "Nome antigo", "Eva")], fields: fields)
        let list = protection.receive(full)
        XCTAssertEqual(list.name, "Eva")
        XCTAssertEqual(list.contactName, "Irmã")
        XCTAssertTrue(list.matchesContactName("irm", contacts: false))
        XCTAssertFalse(list.matchesContactName("Eva", contacts: true))
        XCTAssertTrue(list.isHistoryEmpty)
        XCTAssertNil(list.clearToken)
        XCTAssertEqual(protection.content(list)?.nameChanges.first?.fromName, "Nome antigo")
        protection.close()
        XCTAssertNil(protection.content(list))
        XCTAssertTrue(protection.receive(full).nameChanges.isEmpty)
        XCTAssertNil(protection.content(full))
    }

    func testUnicodeIsComparedByteForByteAndTheFirstLegacyNameIsRenderedSafely() throws {
        let a = "é", b = "e\u{301}"
        for (old, new) in [(a, b), (b, a)] {
            let first = event(1, old, new)
            let snapshot = try view([first, event(2, new, old)])
            XCTAssertTrue(snapshot.nameChanges[0].toName.utf8.elementsEqual(new.utf8))
            XCTAssertTrue(snapshot.nameChanges[1].toName.utf8.elementsEqual(old.utf8))
            XCTAssertThrowsError(try view([first], name: old))
            XCTAssertThrowsError(try view([first, event(2, old, "Lia")]))
        }
        let prior = try view([event(1, "A\u{200E}B", String(repeating: "🦊", count: 50))])
        XCTAssertEqual(prior.nameChanges[0].fromName, "A\u{FFFD}B")
        XCTAssertNoThrow(try view([event(1, "A", String(repeating: "B", count: 128))]))
    }

    func testMalformedHistoryCannotEnterAnyRoute() throws {
        let first = event(1, "Ana", "Eva")
        for phase in ["joining", "consent", "invalidated"] {
            XCTAssertThrowsError(try view([first], phase: phase))
        }
        XCTAssertThrowsError(try view([first], name: "", phase: "invalidated",
                                      fields: ["contact_deleted": true, "revocation_pending": false]))
        XCTAssertThrowsError(try view([first, event(1, "Eva", "Lia")]))
        XCTAssertThrowsError(try view([event(1, "Ana", "Eva", after: 1), event(2, "Eva", "Lia")], rows: [row(1)]))
        for id in ["", key(2, bytes: 15), key(2, bytes: 17), String(key(1).dropLast())] {
            var invalid = first
            invalid["id"] = id
            XCTAssertThrowsError(try view([invalid]))
        }
        for n in [-1, 1] {
            XCTAssertThrowsError(try view([event(1, "Ana", "Eva", after: n)]))
        }
        for name in ["", " Ana", "Ana", "A\nb", "A\u{2067}B", "A\u{200E}B", "A\u{2028}B",
                     String(repeating: "🦊", count: 51), String(repeating: "x", count: 129)] {
            XCTAssertThrowsError(try view([event(1, "Ana", name)]))
        }
    }
}
