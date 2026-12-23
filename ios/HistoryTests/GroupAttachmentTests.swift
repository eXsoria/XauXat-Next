import Foundation
import XCTest
@testable import XauXatNext

final class GroupAttachmentTests: XCTestCase {
    func testRoomFileCommandsAndRestrictedSnapshot() throws {
        XCTAssertTrue(GroupResponse.Room.Phase.ready.canReadFiles)
        XCTAssertTrue(GroupResponse.Room.Phase.offering.canReadFiles)
        XCTAssertFalse(GroupResponse.Room.Phase.leaving.canReadFiles)
        XCTAssertFalse(GroupResponse.Room.Phase.deleted.canReadFiles)
        let group = XauCatalogueQueue.group("room")
        let vault = XauCatalogueQueue.vault("room")
        let transfer = UUID()
        var clip = XauPickedAttachment(name: "voice.m4a", kind: "voice", data: Data([1, 2, 3]),
                                       preview: nil, duration: 2)
        let command = try group.upload(clip, caption: "Olá", as: "Perfil", transfer: transfer)
        let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: JSONEncoder().encode(command)) as? [String: Any])
        let payload = try XCTUnwrap(object["file"] as? [String: Any])
        XCTAssertEqual(object["op"] as? String, "group_attach")
        XCTAssertEqual(payload["data"] as? String, "AQID")
        XCTAssertEqual(payload["transfer"] as? String, transfer.uuidString)
        XCTAssertEqual(Set(payload.keys), ["kind", "name", "data", "duration", "caption", "transfer"])
        XCTAssertEqual(try vault.upload(clip, caption: "", as: "Perfil", transfer: transfer).op, "vault_attach")
        clip.single = .listenOnce
        XCTAssertThrowsError(try group.upload(clip, caption: "", as: "Perfil", transfer: transfer))

        func row(_ extra: String = "") throws -> GroupResponse.Row {
            let json = """
            {"id":"r","author":"a","text":"Olá","outgoing":false,"deleted":false,"edited":false,
             "can_forward":true,"can_reply":true,"attachment":{"name":"voice.m4a","kind":"voice",
             "duration":2,"size":3,"ready":true,"cancelled":false\(extra)}}
            """
            let bytes = Data(json.utf8)
            return try GroupResponse.read(GroupResponse.Row.self) { output in
                output.replaceSubrange(0..<bytes.count, with: bytes)
                return Int64(bytes.count)
            }
        }
        let original = try row()
        XCTAssertFalse(original.forwardable)
        XCTAssertFalse(original.replyable)
        XCTAssertEqual(try group.download(original, transfer: transfer),
                       ["op": "group_attachment", "id": "room", "row": "r", "transfer": transfer.uuidString])
        XCTAssertEqual(try vault.download(original, transfer: transfer)["op"], "vault_attachment")
        for field in [#","code_lock":"audio""#, #","open_count":1"#, #","allow_save":true"#] {
            let restricted = try row(field)
            XCTAssertFalse(original.sameRevision(as: restricted))
            XCTAssertNil(restricted.file)
            XCTAssertThrowsError(try group.download(restricted, transfer: transfer))
        }
    }
}
