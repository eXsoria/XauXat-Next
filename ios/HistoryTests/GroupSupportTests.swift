import Foundation
import XCTest
@testable import XauXatNext

final class GroupSupportTests: XCTestCase {
    func testSupportBindsRoomAndModeratorSetBeforeSending() throws {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        func key(_ n: UInt8) -> String { Data(repeating: n, count: 32).base64EncodedString() }
        func member(_ id: String, _ role: String, local: Bool = false) throws -> GroupResponse.Member {
            let data = """
            {"id":"\(id)","role":"\(role)","phase":"\(local ? "local" : "connected")",
             "is_me":\(local),"is_creator":\(role == "owner")}
            """
            return try decoder.decode(GroupResponse.Member.self, from: Data(data.utf8))
        }
        let room = try decoder.decode(GroupResponse.Room.self, from: Data("""
        {"id":"G","phase":"connected","role":"observer","can_invite":false,"can_post":false}
        """.utf8))
        let me = try member(key(1), "observer", local: true)
        let owner = try member(key(2), "owner"), other = try member(key(3), "member")
        let roster = [me, owner, other]
        func scope() throws -> GroupResponse.ReportScope {
            try XCTUnwrap(GroupResponse.ReportScope(account: UUID(), room: room, session: UUID(), members: roster))
        }
        let active = try scope()
        let result = try decoder.decode(GroupResponse.SupportTopics.self, from: Data("""
        {"topics":[{"member":"\(me.id)","is_me":true,"unread_count":1,"last_ms":42,"through":"\(key(4))"}]}
        """.utf8))
        let topic = try XCTUnwrap(result.validated(for: active, members: roster).first)
        XCTAssertThrowsError(try topic.action(in: active, delete: true))
        let chat = try decoder.decode(GroupResponse.SupportChat.self, from: Data("""
        {"messages":[{"id":"\(key(4))","name":"Admin","outgoing":false,"text":"Olá","time_ms":42}],
        "expected":"\(key(5))","recipients":["\(owner.id)"]}
        """.utf8)).validated()
        let audience = try XCTUnwrap(chat.audience(active, topic: topic, members: roster))
        let request = try audience.command("Obrigado", current: audience)
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: String]
        XCTAssertEqual(encoded, ["op":"group_support_post","id":"G","member":me.id,"expected":key(5),"text":"Obrigado"])
        let promoted = try member(other.id, "moderator")
        XCTAssertNil(chat.audience(active, topic: topic, members: [me, owner, promoted]))
        XCTAssertNil(chat.audience(active, topic: topic, members: [me, other]))
        XCTAssertThrowsError(try audience.command("Olá", current: chat.audience(scope(), topic: topic, members: roster)))
        XCTAssertThrowsError(try audience.command("xauxat-code-lock:v1:", current: audience))
        XCTAssertThrowsError(try audience.command(String(repeating: "á", count: 2049), current: audience))
        XCTAssertThrowsError(try audience.command("", current: audience))
        XCTAssertEqual(try topic.action(in: active, delete: false).through, key(4))
    }
}
