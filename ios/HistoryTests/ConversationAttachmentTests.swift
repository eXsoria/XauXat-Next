import Foundation
import XCTest
@testable import XauXatNext

final class ConversationAttachmentTests: XCTestCase {
    func testGalleryOnlyPagesBetweenOrdinaryAccessibleImagesAndVideos() {
        func photo(_ id: UInt8) -> XauHistory.Message {
            var row = XauHistory.Message(id: Data(repeating: id, count: 16), text: "", state: .received)
            row.attachment = ConversationAttachment(name: "foto.jpg", kind: "image", size: 32, ready: true,
                                                     cancelled: false, preview: nil)
            return row
        }
        let first = photo(1)
        var hidden = photo(2)
        hidden.markedDeleted = true
        var once = photo(3)
        once.attachment?.mode = "view_once"
        var locked = photo(4)
        locked.attachment?.code_lock = "image"
        var clip = photo(5)
        clip.attachment = ConversationAttachment(name: "video.mp4", kind: "video", size: 32, ready: true,
                                                 cancelled: false, preview: nil, duration: 10)
        let rows = [first, hidden, once, locked, clip]
        XCTAssertEqual(XauMediaGallery.adjacent(to: first.rowID, previous: false, in: rows), clip.rowID)
        XCTAssertEqual(XauMediaGallery.adjacent(to: clip.rowID, previous: true, in: rows), first.rowID)
        XCTAssertNil(XauMediaGallery.adjacent(to: locked.rowID, previous: true, in: rows))
        XCTAssertNil(XauMediaGallery.adjacent(to: clip.rowID, previous: false, in: rows))
        XCTAssertNil(XauMediaGallery.adjacent(to: first.rowID, previous: true, in: rows))
    }

    func testInlineActionsRequireOrdinaryReadyMedia() {
        func voice(_ name: String = "audio.m4a", ready: Bool = true, cancelled: Bool = false,
                   seconds: Int = 3) -> ConversationAttachment {
            .init(name: name, kind: "voice", size: 32, ready: ready, cancelled: cancelled,
                  preview: nil, duration: seconds)
        }
        XCTAssertTrue(voice().offersInlineAction(caption: ""))
        XCTAssertFalse(voice(ready: false).offersInlineAction(caption: ""))
        XCTAssertFalse(voice(cancelled: true).offersInlineAction(caption: ""))
        XCTAssertFalse(voice(seconds: 0).offersInlineAction(caption: ""))
        XCTAssertFalse(voice(seconds: 301).offersInlineAction(caption: ""))
        XCTAssertFalse(voice("xauxat-voice-once-123.m4a").offersInlineAction(caption: ""))
        var restricted = voice()
        restricted.mode = "listen_once"
        XCTAssertFalse(restricted.offersInlineAction(caption: ""))
        restricted.mode = nil
        restricted.code_lock = "voice"
        XCTAssertFalse(restricted.offersInlineAction(caption: ""))
        let name = "sticker_\(UUID().uuidString).png"
        var sticker = ConversationAttachment(name: name, kind: "image", size: 32, ready: true,
                                             cancelled: false, preview: nil)
        XCTAssertTrue(sticker.offersInlineAction(caption: name))
        XCTAssertFalse(sticker.offersInlineAction(caption: "Foto"))
        sticker.mode = "view_once"
        XCTAssertFalse(sticker.offersInlineAction(caption: ""))
    }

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

    func testOneTimeMediaNeverUsesTheOrdinaryFileOrThumbnailPath() throws {
        let payload = Data([1, 2, 3])
        var image = XauPickedAttachment(name: "exemplo.jpg", kind: "image", data: payload,
                                        preview: "data:image/jpg;base64,AQID", single: .pressToView)
        var body = try JSONEncoder().encode(ConversationAttachment.upload(image, caption: "Olá"))
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(fields["mode"] as? String, "press_to_view")
        XCTAssertNil(fields["preview"])
        image.allowSave = true
        XCTAssertThrowsError(try ConversationAttachment.upload(image, caption: ""))
        image.single = .viewOnce
        body = try JSONEncoder().encode(ConversationAttachment.upload(image, caption: ""))
        fields = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(fields["allow_save"] as? Bool, true)
        XCTAssertNil(fields["preview"])
        let row = XauHistory.Message.RowID(outgoing: false, bytes: Data(repeating: 3, count: 16))
        var audio = ConversationAttachment(name: "xauxat-voice-once-demo.m4a", kind: "voice", size: 3,
                                            ready: true, cancelled: false, preview: nil, duration: 2)
        XCTAssertFalse(audio.available)
        XCTAssertFalse(audio.canPresent(row))
        audio.mode = "listen_once"
        audio.open_count = 0
        XCTAssertTrue(audio.canPresent(row))
        XCTAssertFalse(audio.canPresent(.init(outgoing: true, bytes: row.bytes)))
        XCTAssertThrowsError(try audio.request(for: row))
        XCTAssertThrowsError(try audio.singleRequest(row, opening: true))
        XCTAssertEqual(try audio.singleRequest(row, opening: false)["op"], "prepare_attachment")
        audio.prepared = true
        XCTAssertEqual(try audio.singleRequest(row, opening: true)["op"], "open_attachment")
        audio.open_count = 1
        XCTAssertThrowsError(try audio.singleRequest(row, opening: true))
        XCTAssertFalse(audio.canPresent(row))
        audio.mode = "unknown"
        XCTAssertFalse(audio.available)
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
        XCTAssertTrue(incoming.canReply)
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
