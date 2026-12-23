import Foundation
import XCTest
@testable import XauXatNext

final class ConversationAttachmentTests: XCTestCase {
    func testUploadAndDownloadStaySeparateAcrossDirections() throws {
        let payload = Data([0, 0xff, 0x7f])
        let picked = XauPickedAttachment(name: "exemplo.txt", kind: "file", data: payload, preview: nil)
        let request = try ConversationAttachment.upload(picked, caption: "Olá!")
        let command = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: String])
        XCTAssertEqual(command["op"], "attach")
        XCTAssertEqual(command["data"], payload.base64EncodedString())
        XCTAssertEqual(command["caption"], "Olá!")
        XCTAssertNil(command["preview"])
        let audio = XauPickedAttachment(name: "voice.m4a", kind: "voice", data: payload, preview: nil, duration: 7)
        let body = try JSONEncoder().encode(ConversationAttachment.upload(audio, caption: ""))
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(fields["duration"] as? Int, 7)
        XCTAssertEqual(fields["data"] as? String, payload.base64EncodedString())
        var invalid = audio
        invalid.duration = 0
        XCTAssertThrowsError(try ConversationAttachment.upload(invalid, caption: ""))
        XCTAssertThrowsError(try ConversationAttachment.upload(picked, caption: String(repeating: "\n", count: 2049)))
        let id = Data(repeating: 3, count: 16)
        let info = ConversationAttachment(name: "exemplo.txt", kind: "file", size: 3, ready: true,
                                          cancelled: false, preview: nil)
        for outgoing in [false, true] {
            let request = try info.request(for: .init(outgoing: outgoing, bytes: id))
            XCTAssertEqual(request, ["op": "attachment", "id": id.base64EncodedString(),
                                     "direction": outgoing ? "sent" : "received"])
        }
        let oversized = ConversationAttachment(name: "a.pdf", kind: "file", size: 8_388_609,
                                               ready: true, cancelled: false, preview: nil)
        XCTAssertThrowsError(try oversized.request(for: .init(outgoing: false, bytes: id)))
        let thumb = Data(repeating: 3, count: 9_600)
        XCTAssertEqual(ConversationAttachment.previewBytes("data:image/jpg;base64," + thumb.base64EncodedString()), thumb)
    }

    func testFileCannotBeSentAsAPlainTextName() throws {
        let id = Data(repeating: 3, count: 16)
        let attachment = ["name": "a.pdf", "size": 6, "kind": "file", "ready": true, "cancelled": false] as [String: Any]
        var row: [String: Any] = ["id": id.base64EncodedString(), "state": 0, "text": "a.pdf", "attachment": attachment]
        func read() throws -> XauHistory.Message {
            let data = try JSONSerialization.data(withJSONObject: [
                "phase": "active", "name": "Maria", "link": "", "rows": [row]
            ])
            return try XCTUnwrap(PairedSnapshot(data: data).rows.first)
        }
        let incoming = try read()
        XCTAssertTrue(incoming.attachment?.available == true)
        XCTAssertFalse(incoming.canReply)
        XCTAssertNil(ConversationExport(incoming))
        let sent = XauHistory.Message(id: id, text: incoming.text, state: .accepted,
                                      createdAt: Date(), attachment: incoming.attachment)
        let erasure = try XCTUnwrap(ConversationErasure(sent))
        XCTAssertFalse(erasure.canMarkForEveryone())
        XCTAssertEqual(erasure.command(in: [sent])?["op"], "erase")
        row["marked_deleted"] = true
        XCTAssertNil(try read().attachment)
    }
}
