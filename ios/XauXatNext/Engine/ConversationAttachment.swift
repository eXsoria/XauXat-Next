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
    var duration: Int?

    var supported: Bool {
        guard !name.lowercased().hasPrefix("xauxat-voice-once-"),
              size > 0, size <= UInt64(XauPickedAttachment.maxBytes),
              !["", ".", ".."].contains(name.trimmingCharacters(in: .whitespacesAndNewlines)),
              name.utf8.count <= 255, !name.contains(where: { "/\\:".contains($0) }),
              name.rangeOfCharacter(from: .controlCharacters) == nil else { return false }
        switch kind {
        case "file", "image": return duration == nil
        case "voice": return (1...300).contains(duration ?? 0)
        case "video": return (0...86_400).contains(duration ?? -1)
        default: return false
        }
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

    struct Upload: Encodable, Sendable {
        let op = "attach"
        let kind: String
        let name: String
        let caption: String
        let preview: String?
        let duration: Int?
        let data: Data
    }

    static func upload(_ file: XauPickedAttachment, caption: String) throws -> Upload {
        let check = Self(name: file.name, kind: file.kind, size: UInt64(file.data.count),
                         ready: true, cancelled: false, preview: file.preview, duration: file.duration)
        guard validCaption(caption), check.supported else { throw PairedFailure.invalid }
        if file.kind == "image" || file.kind == "video" {
            guard let preview = file.preview, let data = previewBytes(preview),
                  !data.isEmpty, data.count <= 6144 else { throw PairedFailure.invalid }
        } else if file.preview != nil { throw PairedFailure.invalid }
        return Upload(kind: file.kind, name: file.name, caption: caption, preview: file.preview,
                      duration: file.duration, data: file.data)
    }
}
