import Foundation
import XCTest
@testable import XauXatNext

final class GroupModelTests: XCTestCase {
    func testCatalogueAndContactUseSeparateRuntimeFields() throws {
        let uuid = try XCTUnwrap(UUID(uuidString: "00010203-0405-0607-0809-0A0B0C0D0E0F"))
        let id = GroupResponse.groupID(uuid)
        XCTAssertEqual(id, "AAECAwQFBgcICQoLDA0ODw==")
        let name = try XCTUnwrap(GroupResponse.cleanName("  Amigos 👋\n"))
        XCTAssertEqual(name, "Amigos 👋")
        XCTAssertNil(GroupResponse.cleanName("   "))
        XCTAssertNil(GroupResponse.cleanName("nome\nnovo"))
        var join = try GroupCommand.join(token: "selection", as: "  Ana 👋  ")
        join.contact = 17
        XCTAssertThrowsError(try GroupCommand.join(token: "selection", as: nil))
        XCTAssertThrowsError(try GroupCommand.join(token: "selection", as: "  "))
        let parameters = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(join)) as? [String: Any])
        XCTAssertEqual(parameters["contact"] as? Int, 17)
        XCTAssertEqual(parameters["name"] as? String, "Ana 👋")
        XCTAssertEqual(try GroupCommand.join(token: "selection", as: "Ana 👩‍💻").name, "Ana 👩‍💻")
        XCTAssertThrowsError(try GroupCommand.join(token: "selection", as: String(repeating: "A", count: 51)))
        XCTAssertEqual(Set(parameters.keys), Set(["op", "token", "contact", "name"]))
        let post = GroupCommand(op: "group_post", id: id, name: name, text: "Olá")
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(post)) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), Set(["op", "id", "name", "text"]))
    }

    func testOnlyAnEstablishedGroupWithPermissionCanPost() throws {
        let payload = Data("""
        {"groups":[
          {"id":"A","phase":"ready","can_post":true,"can_invite":true},
          {"id":"B","phase":"confirming","can_post":false,"can_invite":false},
          {"id":"C","phase":"connected","name":"Sala","member_count":2,"can_post":true,"can_invite":true},
          {"id":"D","phase":"connected","member_count":3,"can_post":false,"can_invite":false},
          {"id":"E","phase":"unavailable","can_post":false,"can_invite":false}
        ]}
        """.utf8)
        var calls = 0
        let list = try GroupResponse.read(GroupResponse.List.self) { bytes in
            calls += 1
            if calls == 1 { return 8100 }
            bytes.replaceSubrange(0..<payload.count, with: payload)
            return Int64(payload.count)
        }
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(list.groups.filter(\.writable).map(\.id), ["C"])
        XCTAssertEqual(list.groups.filter(\.mayInvite).map(\.id), ["A", "C"])
        XCTAssertEqual(list.groups.filter(\.connectingMembers).map(\.id), ["D"])
        XCTAssertEqual(list.groups.filter(\.needsNetwork).map(\.id), ["B", "C", "D"])
        XCTAssertEqual(list.groups[2].memberCount, 2)
        XCTAssertThrowsError(try GroupResponse.read(GroupResponse.List.self) { _ in 16 * 1024 * 1024 + 1 })
    }

    func testHistoryRetainsSenderTimeAndLocalStatus() throws {
        let payload = Data("""
        {"id":"G","rows":[
        {"id":"1","author":"A","name":"Ana","text":"Oi","outgoing":true,"created_ms":2000,
         "edited":false,"deleted":false,"state":"queued"},
        {"id":"2","author":"B","name":"Bia","text":"Olá","outgoing":false,"broker_ms":4000,
         "edited":true,"deleted":false,"state":null}]}
        """.utf8)
        let result = try GroupResponse.read(GroupResponse.History.self) { bytes in
            bytes.replaceSubrange(0..<payload.count, with: payload)
            return Int64(payload.count)
        }
        XCTAssertEqual(result.rows.map(\.name), ["Ana", "Bia"])
        XCTAssertEqual(result.rows.map(\.status), ["A enviar…", nil])
        XCTAssertEqual(result.rows.last?.date?.timeIntervalSince1970, 4)
    }
}
