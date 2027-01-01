import Foundation
import XCTest
@testable import XauXatNext

final class SharedVaultTests: XCTestCase {
    func testSharedFileRequiresTheSameRoomSessionAndDescription() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let raw = """
        {"id":"R","author":"A","text":"Ficheiro","outgoing":false,"deleted":false,"edited":false,
        "attachment":{"name":"nota.txt","kind":"file","size":3,"ready":true,"cancelled":false}}
        """
        func row(_ value: String) throws -> GroupResponse.Row {
            try decoder.decode(GroupResponse.Row.self, from: Data(value.utf8))
        }
        let item = try row(raw), account = UUID(), session = UUID()
        let source = SharedVault.FileSource(account: account, room: "A", session: session, row: item)
        XCTAssertNotNil(source.resolve(account: account, room: "A", session: session, rows: [item]))
        XCTAssertNil(source.resolve(account: UUID(), room: "A", session: session, rows: [item]))
        XCTAssertNil(source.resolve(account: account, room: "B", session: session, rows: [item]))
        XCTAssertNil(source.resolve(account: account, room: "A", session: UUID(), rows: [item]))
        let changed = try row(raw.replacingOccurrences(of: "nota.txt", with: "outra.txt"))
        XCTAssertNil(source.resolve(account: account, room: "A", session: session, rows: [changed]))
        let hidden = try row(raw.replacingOccurrences(of: "\"deleted\":false", with: "\"deleted\":true"))
        XCTAssertNil(source.resolve(account: account, room: "A", session: session, rows: [hidden]))
        XCTAssertNil(source.resolve(account: account, room: "A", session: session, rows: []))
    }

    @MainActor func testSharedGalleryCannotCrossVaultSessions() throws {
        func photo(_ id: String) throws -> GroupResponse.Row {
            let raw = """
            {"id":"\(id)","author":"A","text":"Foto","outgoing":false,"deleted":false,"edited":false,
             "attachment":{"name":"foto.jpg","kind":"image","size":3,"ready":true,"cancelled":false}}
            """
            return try JSONDecoder().decode(GroupResponse.Row.self, from: Data(raw.utf8))
        }
        let first = try photo("first"), last = try photo("last")
        let rows = [first, last]
        let owner = UUID(), session = UUID()
        var active = session
        let gallery = XauRoomGallery(rows: { rows }, permits: { row in
            let source = SharedVault.FileSource(account: owner, room: "A", session: session, row: row)
            return source.resolve(account: owner, room: "A", session: active, rows: rows) != nil
        }, fetch: { _ in throw PairedFailure.closed })
        XCTAssertEqual(gallery.adjacent(to: first, previous: false)?.id, last.id)
        active = UUID()
        XCTAssertFalse(gallery.accepts(last))
        XCTAssertNil(gallery.adjacent(to: first, previous: false))
    }

    func testSharedVaultQueuesInvitationsAndNotesAreSeparate() throws {
        let queue = XauCatalogueQueue.vault("A")
        let group = XauCatalogueQueue.group("A")
        XCTAssertEqual(Set([queue, queue, group]).count, 2)
        XCTAssertEqual(queue.poll.op, "vault_poll")
        XCTAssertEqual(queue.flush.op, "vault_flush")
        XCTAssertEqual(group.poll.op, "group_poll")
        XCTAssertEqual(group.flush.op, "group_flush")
        let create = try SharedVault.create(id: "A", title: " Notas ", name: "Ana")
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(create)) as? [String: String]
        XCTAssertEqual(json, ["op":"vault_create", "id":"A", "name":"Notas", "owner_name":"Ana"])

        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let list = """
        {"groups":[{"id":"A","phase":"connected","name":"Notas","role":"member","can_post":true,
        "can_invite":true,"last_text":"não incluir esta prévia","unread_count":1}]}
        """
        let room = try XCTUnwrap(try decoder.decode(SharedVault.List.self, from: Data(list.utf8)).groups.first)
        XCTAssertTrue(room.receiving)
        XCTAssertTrue(room.writable)
        XCTAssertFalse(room.mayInvite)
        XCTAssertFalse(String(describing: room).contains("não incluir esta prévia"))
        let offer = GroupResponse.Offer(token: "tmp", name: "Notas", role: "member", approved: false, available: true)
        XCTAssertThrowsError(try SharedVault.decide(offer, joining: true, name: nil))
        XCTAssertEqual(try SharedVault.decide(offer, joining: false, name: nil).op, "vault_decline")
        let join = try SharedVault.decide(offer, joining: true, name: "Ana")
        XCTAssertEqual(join.op, "vault_join")
        XCTAssertEqual(join.token, offer.token)
        let accepted = GroupResponse.Offer(token: "ok", name: "Notas", role: "member", approved: true, available: true)
        XCTAssertThrowsError(try SharedVault.decide(accepted, joining: false, name: nil))
        XCTAssertTrue(SharedVault.valid("Nota partilhada"))
        XCTAssertFalse(SharedVault.valid(String(repeating: "A", count: 12_001)))
        XCTAssertFalse(SharedVault.valid("  \n"))
    }
}
