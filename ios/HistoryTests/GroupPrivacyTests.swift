import Foundation
import XCTest
@testable import XauXatNext

final class GroupPrivacyTests: XCTestCase {
    func testArchivedRoomsLeaveSearchAndBadgeWhileIndividualLockSurvivesRestore() throws {
        let payload = Data("""
        {"groups":[
          {"id":"A","phase":"connected","name":"Equipa","can_post":true,"can_invite":true,
           "last_text":"Reservado","unread_count":7},
          {"id":"B","phase":"connected","name":"Amigos","can_post":true,"can_invite":false,
           "last_text":"Até logo","unread_count":2}
        ]}
        """.utf8)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let rooms = try decoder.decode(GroupResponse.List.self, from: payload).groups
        let owner = UUID(), key = Data(repeating: 1, count: 32).base64EncodedString()
        var state = GroupPrivacy(owner: owner)
        XCTAssertTrue(state.listings(rooms).isEmpty)
        state.keys = ["A": key, "B": Data(repeating: 2, count: 32).base64EncodedString()]
        let stale = try XCTUnwrap(state.unlockedRoute("A", grant: nil))
        var other = GroupPrivacy(owner: UUID())
        other.keys = state.keys
        XCTAssertFalse(other.accepts(stale))
        state.locks["A"] = .init(id: UUID(), method: .separatePIN)
        XCTAssertFalse(state.accepts(stale))
        XCTAssertNil(state.unlockedRoute("A", grant: nil))
        XCTAssertEqual(state.listings(rooms).first?.preview, "Conversa trancada")
        XCTAssertEqual(state.listings(rooms).map(\.badge), [0, 2])
        let base = GroupArchive(revision: UUID(), pin: UUID(), entries: [])
        let next = try base.changing(key, hidden: true)
        let stored = try JSONDecoder().decode(GroupArchive.self, from: JSONEncoder().encode(next))
        XCTAssertTrue(stored.valid)
        let stamp = ConversationLock.Stamp(id: UUID(), method: .appPIN)
        state.updateArchive(stored, stamp: stamp)
        XCTAssertEqual(state.listings(rooms).map(\.title), ["Amigos"])
        XCTAssertEqual(state.listings(rooms).map(\.badge), [2])
        XCTAssertThrowsError(try stored.changing(key, hidden: true))
        state.updateArchive(try stored.changing(key, hidden: false), stamp: stamp)
        XCTAssertNil(state.unlockedRoute("A", grant: nil))
        XCTAssertEqual(state.listings(rooms).first?.preview, "Conversa trancada")
        XCTAssertEqual(state.listings(rooms).first?.unread, 7)
    }
}
