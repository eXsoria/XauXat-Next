import Foundation

enum XauSingleMode: String, Encodable, Sendable {
    case viewOnce = "view_once", pressToView = "press_to_view", listenOnce = "listen_once"

    var label: String {
        switch self {
        case .viewOnce: return "Ver uma vez"
        case .pressToView: return "Manter premido para ver"
        case .listenOnce: return "Ouvir uma vez"
        }
    }

    var icon: String {
        switch self {
        case .viewOnce: return "1.circle"
        case .pressToView: return "hand.tap"
        case .listenOnce: return "waveform.circle"
        }
    }

    func permits(kind: String, saving: Bool) -> Bool {
        switch self {
        case .viewOnce: return kind == "image"
        case .pressToView: return kind == "image" && !saving
        case .listenOnce: return kind == "voice" && !saving
        }
    }
}

/// The snapshot carries only a description and a small inline preview.
/// The engine chooses the server, resolves the local cache and verifies the bytes.
struct ConversationAttachment: Codable, Equatable, Sendable {
    let name: String
    let kind: String
    let size: UInt64
    let ready: Bool
    let cancelled: Bool
    let preview: String?
    var duration: Int?
    var mode: String?
    var allow_save: Bool?
    var open_count: Int?
    var prepared: Bool?
    var code_lock: String?

    var single: XauSingleMode? { mode.flatMap(XauSingleMode.init(rawValue:)) }
    var restricted: Bool {
        if code_lock != nil || mode != nil || allow_save == true || (open_count ?? 0) != 0 { return true }
        let lower = name.lowercased()
        return ["xauxat-voice-once-", "xauxat-otv-ns-", "xauxat-otv-as-"].contains { lower.hasPrefix($0) }
    }

    var largeDocument: Bool {
        kind == "file" && size > UInt64(XauPickedAttachment.maxBytes) &&
            size <= UInt64(XauPickedAttachment.maxDocumentBytes) && preview == nil && duration == nil &&
            !restricted && allow_save == nil && prepared == nil && open_count == nil
    }

    var supported: Bool {
        guard code_lock == nil, size > 0, size <= UInt64(XauPickedAttachment.maxBytes) || largeDocument,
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

    var available: Bool { ready && !cancelled && supported && !restricted }

    func sticker(caption: String) -> Bool {
        XauXatExpression.sticker(name: name, kind: kind, caption: caption, available: available)
    }

    func hidesTail(caption: String) -> Bool {
        available && (kind == "image" || kind == "video") && (caption.isEmpty || caption == name)
    }

    func offersInlineAction(caption: String) -> Bool {
        available && (kind == "voice" || sticker(caption: caption))
    }

    func canPresent(_ id: XauHistory.Message.RowID) -> Bool {
        guard code_lock == nil else { return false }
        guard restricted else { return available }
        return !id.outgoing && ready && !cancelled && supported && open_count == 0 &&
            single?.permits(kind: kind, saving: allow_save == true) == true
    }

    func singleRequest(_ id: XauHistory.Message.RowID, opening: Bool) throws -> [String: String] {
        guard let single, canPresent(id), id.bytes.count == 16,
              !opening || prepared == true else { throw PairedFailure.refused }
        return ["op": opening ? "open_attachment" : "prepare_attachment", "direction": "received",
                "id": id.bytes.base64EncodedString(), "mode": single.rawValue]
    }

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
        guard available, !largeDocument, id.bytes.count == 16 else { throw PairedFailure.refused }
        return ["op": "attachment", "direction": id.outgoing ? "sent" : "received",
                "id": id.bytes.base64EncodedString()]
    }

    static func validLargeDocument(_ file: XauPickedAttachment, caption: String) -> Bool {
        guard file.largeDocument != nil, file.data.isEmpty, file.single == nil, !file.allowSave,
              validCaption(caption) else { return false }
        let check = Self(name: file.name, kind: file.kind, size: UInt64(file.byteCount),
                         ready: true, cancelled: false, preview: file.preview, duration: file.duration)
        return check.largeDocument && check.available
    }

    struct Upload: Encodable, Sendable {
        let op = "attach"
        var transfer: UUID? = nil
        var reply: [String: String]? = nil
        let kind: String
        let name: String
        let caption: String
        let preview: String?
        let duration: Int?
        let data: Data
        let mode: XauSingleMode?
        let allow_save: Bool?
    }

    static func upload(_ file: XauPickedAttachment, caption: String) throws -> Upload {
        guard file.largeDocument == nil, file.data.count <= XauPickedAttachment.maxBytes else {
            throw PairedFailure.invalid
        }
        let check = Self(name: file.name, kind: file.kind, size: UInt64(file.data.count),
                         ready: true, cancelled: false, preview: file.preview, duration: file.duration)
        guard validCaption(caption), check.supported, !check.restricted else { throw PairedFailure.invalid }
        if let single = file.single {
            guard single.permits(kind: file.kind, saving: file.allowSave),
                  file.kind != "image" || file.data.count <= XauPickedAttachment.maxBytes - 16
            else { throw PairedFailure.invalid }
        } else if file.allowSave {
            throw PairedFailure.invalid
        } else if file.kind == "image" || file.kind == "video" {
            guard let preview = file.preview, let data = previewBytes(preview),
                  !data.isEmpty, data.count <= 6144 else { throw PairedFailure.invalid }
        } else if file.preview != nil { throw PairedFailure.invalid }
        return Upload(kind: file.kind, name: file.name, caption: caption,
                      preview: file.single == nil ? file.preview : nil, duration: file.duration, data: file.data,
                      mode: file.single, allow_save: file.single == .viewOnce ? file.allowSave : nil)
    }
}
