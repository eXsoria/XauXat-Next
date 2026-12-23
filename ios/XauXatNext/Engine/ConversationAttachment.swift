import Foundation

/// The snapshot carries only a description and a small inline preview.
/// The engine chooses the server, resolves the local cache and verifies the bytes.
struct ConversationAttachment: Decodable, Equatable, Sendable {
    let name: String
    let kind: String
    let size: UInt64
    let ready: Bool
    let cancelled: Bool
    let preview: String?

    var supported: Bool {
        guard kind == "file" || kind == "image", size > 0, size <= UInt64(XauPickedAttachment.maxBytes),
              !["", ".", ".."].contains(name.trimmingCharacters(in: .whitespacesAndNewlines)),
              name.utf8.count <= 255, !name.contains(where: { "/\\:".contains($0) }),
              name.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        return true
    }

    var available: Bool { ready && !cancelled && supported }

    static func previewBytes(_ uri: String?) -> Data? {
        guard let uri, uri.utf8.count <= 14_000, let comma = uri.firstIndex(of: ","),
              ["data:image/jpg;base64", "data:image/jpeg;base64", "data:image/png;base64"]
                .contains(String(uri[..<comma])) else { return nil }
        return Data(base64Encoded: String(uri[uri.index(after: comma)...]))
    }

    static func validCaption(_ text: String) -> Bool {
        guard text.utf8.count <= 4096, !XauHistory.Message.protectedContent(text) else { return false }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        guard let encoded = try? encoder.encode(text) else { return false }
        return encoded.count <= 4098 // 4096 bytes plus two JSON quotes
    }

    func request(for id: XauHistory.Message.RowID) throws -> [String: String] {
        guard available, id.bytes.count == 16 else { throw PairedFailure.refused }
        return ["op": "attachment", "direction": id.outgoing ? "sent" : "received",
                "id": id.bytes.base64EncodedString()]
    }

    static func upload(_ file: XauPickedAttachment, caption: String) throws -> [String: String] {
        guard validCaption(caption), !file.data.isEmpty, file.data.count <= XauPickedAttachment.maxBytes else {
            throw PairedFailure.invalid
        }
        var fields = ["op": "attach", "kind": file.kind, "name": file.name, "caption": caption]
        if file.kind == "image" {
            guard let preview = file.preview, let data = previewBytes(preview),
                  !data.isEmpty, data.count <= 6144 else { throw PairedFailure.invalid }
            fields["preview"] = preview
        } else if file.kind != "file" || file.preview != nil { throw PairedFailure.invalid }
        fields["data"] = file.data.base64EncodedString()
        return fields
    }
}
