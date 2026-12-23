import Foundation
import XCTest
@testable import XauXatNext

final class GroupInvitationTests: XCTestCase {
    func testAbsoluteDeadlineRevocationAndExpiredOffer() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let now = Date(timeIntervalSince1970: 100)
        let raw = """
        {"id":"G","phase":"connected","name":"Notas","role":"owner","can_post":true,"can_invite":true}
        """
        let room = try decoder.decode(GroupResponse.Room.self, from: Data(raw.utf8))
        let roster = """
        [{"id":"A","role":"owner","phase":"local","is_me":true,"is_creator":true},
         {"id":"B","role":"member","phase":"offering","is_me":false,"is_creator":false,
          "can_revoke":true,"invite_expires_at":120}]
        """
        let members = try decoder.decode([GroupResponse.Member].self, from: Data(roster.utf8))
        let pending = try XCTUnwrap(room.pendingMember(in: members, now: now))
        let owner = UUID(), session = UUID()
        func send(_ end: Int64?, retry: Bool, at time: Date = Date(timeIntervalSince1970: 100)) throws -> [String: Any] {
            let choice = GroupInvitation.Selection(account: owner, session: session, room: room.id, title: room.title,
                                                  role: .member, pending: retry ? pending : nil, expiresAt: end)
            let command = try choice.command(owner: owner, ticket: session, current: room, members: retry ? members : [], now: time)
            return try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(command)) as? [String: Any])
        }
        XCTAssertNil(try send(nil, retry: false)["expires_at"])
        XCTAssertEqual(try send(120, retry: true)["expires_at"] as? Int, 120)
        XCTAssertThrowsError(try send(120, retry: true, at: Date(timeIntervalSince1970: 120)))
        XCTAssertThrowsError(try send(121, retry: true))
        XCTAssertThrowsError(try send(253_402_300_800, retry: false))
        let revoke = GroupInvitation.Revocation(account: owner, session: session, room: room.id, member: pending)
        let command = try revoke.command(owner: owner, ticket: session, selected: room.id, members: members)
        let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(command)) as? [String: String]
        XCTAssertEqual(body, ["op":"group_revoke_invite", "id":"G", "member":"B"])
        XCTAssertThrowsError(try revoke.command(owner: UUID(), ticket: session, selected: room.id, members: members))
        XCTAssertThrowsError(try revoke.command(owner: owner, ticket: UUID(), selected: room.id, members: members))
        XCTAssertThrowsError(try revoke.command(owner: owner, ticket: session, selected: room.id, members: []))
        let offer = #"{"token":"T","available":false,"approved":true,"expired":true,"expires_at":120}"#
        let incoming = try decoder.decode(GroupResponse.Offer.self, from: Data(offer.utf8))
        XCTAssertTrue(incoming.hasExpired(now: now))
        XCTAssertFalse(incoming.mayJoin)
        XCTAssertTrue(incoming.mayDecline)
    }
}
