import Foundation
import XCTest
@testable import XauXatNext

final class ConversationCodeFileTests: XCTestCase {
    typealias JSON = [String: Any]
    let identifier = Data(repeating: 3, count: 16).base64EncodedString()

    func testProtectedConfirmationKeepsTheCaptionAndVoiceMetadataInsideThePayload() throws {
        let body = Data([1, 2, 3])
        var voice = XauPickedAttachment(name: "exemplo.m4a", kind: "voice", data: body, preview: nil, duration: 7)
        let payload = try voice.protectedPayload(caption: "Uma legenda")
        XCTAssertEqual(payload.kind, .audio)
        XCTAssertEqual(payload.fileName, voice.name)
        XCTAssertEqual(payload.body, body)
        XCTAssertEqual(payload.duration, 7)
        XCTAssertEqual(payload.caption, "Uma legenda")
        voice.single = .listenOnce
        XCTAssertThrowsError(try voice.protectedPayload(caption: ""))
        var photo = XauPickedAttachment(name: "exemplo.jpg", kind: "image", data: body, preview: "descartar")
        XCTAssertEqual(try photo.protectedPayload(caption: "").kind, .image)
        photo.allowSave = true
        XCTAssertThrowsError(try photo.protectedPayload(caption: ""))
    }

    // Transport-only fixtures. No cleartext or authentication operation.
    private func blob(_ kind: XauCodeKind) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "version": 1, "kind": kind.rawValue, "kdf": "pbkdf2-sha256", "kdfIterations": 210000,
            "salt": Data(repeating: 2, count: 16).base64EncodedString(),
            "sealedPayload": Data(repeating: 5, count: 90).base64EncodedString()
        ])
    }

    private func message(_ kind: XauCodeKind, sent: Bool = false, prepared: Bool = false,
                         opened: Bool = false, caption: String? = nil) throws -> XauHistory.Message {
        var attachment: JSON = ["name": "opaque.xauxat", "kind": try XCTUnwrap(kind.transportKind),
                                "code_lock": kind.rawValue, "size": try blob(kind).count,
                                "ready": !opened, "cancelled": false]
        if kind == .image {
            attachment["mode"] = "view_once"
            attachment["open_count"] = opened ? 1 : 0
            attachment["prepared"] = prepared
            attachment["allow_save"] = false
        } else if kind != .file { attachment["duration"] = 0 }
        let row: JSON = ["id": identifier, "state": sent ? 5 : 0,
                         "text": caption ?? XauCodeEnvelope.fileWireText(kind: kind), "attachment": attachment]
        let data = try JSONSerialization.data(withJSONObject: [
            "phase": "active", "link": "", "name": "Pessoa", "rows": [row]
        ])
        let view = try PairedSnapshot(data: data)
        return try XCTUnwrap(view.rows.first)
    }

    func testOnlyOpaqueDataUsesTheProtectedTransferPath() throws {
        let transfer = UUID()
        for kind in XauCodeKind.allCases where kind != .text {
            let row = try message(kind)
            let source = try XCTUnwrap(ConversationCodeFile(row))
            XCTAssertFalse(source.file.available)
            XCTAssertFalse(source.file.canPresent(row.rowID))
            XCTAssertThrowsError(try source.file.request(for: row.rowID))
            XCTAssertThrowsError(try source.file.singleRequest(row.rowID, opening: false))
            XCTAssertNil(ConversationExport(row, part: .attachment))
            XCTAssertFalse(row.canReply)
            XCTAssertEqual(try source.read(transfer)["op"], "code_attachment")
            let envelope = try source.checked(blob(kind))
            let upload = try XauCodeFileUpload(envelope, transfer: transfer)
            let data = try JSONEncoder().encode(upload)
            let request = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? JSON)
            XCTAssertEqual(Set(request.keys), ["op", "name", "code_lock", "kind", "caption", "data", "transfer"])
            XCTAssertEqual(request["name"] as? String, "")
            XCTAssertEqual(request["kind"] as? String, kind.transportKind)
            XCTAssertEqual(request["code_lock"] as? String, kind.rawValue)
            XCTAssertEqual(request["caption"] as? String, XauCodeEnvelope.fileWireText(kind: kind))
            XCTAssertEqual(request["data"] as? String, try envelope.encoded().base64EncodedString())
        }
        let mixed = try message(.audio, caption: XauCodeEnvelope.fileWireText(kind: .image))
        XCTAssertNil(mixed.attachment)
        let audio = try XCTUnwrap(ConversationCodeFile(message(.audio)))
        XCTAssertThrowsError(try audio.checked(blob(.image)))
        XCTAssertThrowsError(try audio.consume())
    }

    func testAReceivedPhotoRequiresPreparationAndDurableConsumption() throws {
        let source = try XCTUnwrap(ConversationCodeFile(message(.image)))
        let sent = try XCTUnwrap(ConversationCodeFile(message(.image, sent: true)))
        let ready = try XCTUnwrap(ConversationCodeFile(message(.image, prepared: true)))
        let spent = try XCTUnwrap(ConversationCodeFile(message(.image, opened: true)))
        XCTAssertTrue(source.matches(ready))
        XCTAssertFalse(source.matches(sent))
        XCTAssertThrowsError(try source.consume())
        XCTAssertThrowsError(try sent.consume())
        XCTAssertEqual(try ready.consume(), ["op":"consume_code_attachment", "direction":"received",
                                             "id":identifier, "code_lock":"image"])
        XCTAssertTrue(ready.consumed(spent))
        XCTAssertFalse(ready.consumed(ready))
        XCTAssertThrowsError(try spent.read(UUID()))
        XCTAssertThrowsError(try spent.consume())
    }
}
