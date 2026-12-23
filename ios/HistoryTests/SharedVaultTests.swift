import Foundation
import XCTest
@testable import XauXatNext

final class SharedVaultTests: XCTestCase {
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
