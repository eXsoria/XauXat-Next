import Foundation

extension XauCodeKind {
    var transportKind: String? {
        switch self {
        case .audio: return "voice"
        case .image, .video, .file: return rawValue
        case .text: return nil
        }
    }

    var attachmentTitle: String {
        switch self {
        case .image: return "Fotografia protegida"
        case .video: return "Vídeo protegido"
        case .audio: return "Áudio protegido"
        case .file: return "Ficheiro protegido"
        case .text: return "Mensagem protegida"
        }
    }
}

extension XauPickedAttachment {
    func protectedPayload(caption: String) throws -> XauCodePayload {
        guard let content = XauCodeKind.allCases.first(where: { $0.transportKind == kind }),
              !data.isEmpty, data.count <= XauPickedAttachment.maxBytes, single == nil, !allowSave,
              ConversationAttachment.validCaption(caption) else { throw XauCodeError.invalidEnvelope }
        return XauCodePayload(kind: content, body: data, fileName: name,
                              caption: caption.isEmpty ? nil : caption, duration: duration)
    }
}

/// Only the opaque envelope enters the transport. Source names, media
/// previews and captions stay inside it, even when retrying after a refusal.
struct XauCodeFileUpload: Encodable, Sendable {
    let op = "attach"
    let transfer: UUID
    let kind: String
    let code_lock: String
    let name = ""
    let caption: String
    let data: Data

    init(_ envelope: XauCodeEnvelope, transfer: UUID) throws {
        guard let kind = envelope.kind.transportKind else { throw PairedFailure.invalid }
        self.transfer = transfer
        self.kind = kind
        code_lock = envelope.kind.rawValue
        caption = XauCodeEnvelope.fileWireText(kind: envelope.kind)
        data = try envelope.encoded()
    }
}

struct ConversationCodeFile: Equatable, Sendable {
    typealias Row = XauHistory.Message
    let id: Row.RowID
    let kind: XauCodeKind
    let file: ConversationAttachment

    init?(_ row: Row) {
        guard row.id.count == 16, !row.markedDeleted, !row.live, row.timed == nil,
              let file = row.attachment, !file.cancelled, let kind = file.codeKind,
              kind == XauCodeEnvelope.fileKind(fromWireText: row.text) else { return nil }
        id = row.rowID
        self.kind = kind
        self.file = file
    }

    var available: Bool { file.ready && (file.open_count ?? 0) == 0 }
    var viewOnce: Bool { kind == .image && !id.outgoing }

    // Preparation can change after the transfer. No other change to the
    // current record is accepted between reading and unlocking the file.
    func matches(_ current: Self) -> Bool {
        guard id == current.id, kind == current.kind else { return false }
        var original = file
        original.prepared = current.file.prepared
        return original == current.file
    }

    func read(_ transfer: UUID) throws -> [String: String] {
        guard available else { throw PairedFailure.refused }
        return ["op":"code_attachment", "id":id.bytes.base64EncodedString(),
                "direction":id.outgoing ? "sent" : "received", "code_lock":kind.rawValue,
                "transfer":transfer.uuidString]
    }

    func consume() throws -> [String: String] {
        guard available, viewOnce, file.prepared == true else { throw PairedFailure.refused }
        return ["op":"consume_code_attachment", "id":id.bytes.base64EncodedString(),
                "direction":"received", "code_lock":"image"]
    }

    func consumed(_ current: Self) -> Bool {
        guard viewOnce, id == current.id, kind == current.kind else { return false }
        return file.name == current.file.name && file.size == current.file.size &&
            current.file.prepared == false && current.file.open_count == 1 && !current.file.ready
    }

    func checked(_ data: Data) throws -> XauCodeEnvelope {
        guard data.count == file.size, available else { throw XauCodeError.invalidEnvelope }
        let value = try XauCodeEnvelope.decode(data)
        guard value.kind == kind else { throw XauCodeError.invalidEnvelope }
        return value
    }
}

extension ConversationAttachment {
    var codeKind: XauCodeKind? {
        guard let code_lock, let value = XauCodeKind(rawValue: code_lock), value.transportKind == kind,
              size > 0, size <= UInt64(XauCodeEnvelope.maxFileBytes),
              preview == nil, name.hasSuffix(".xauxat"), name.utf8.count <= 255,
              !name.contains(where: { "/\\:".contains($0) }),
              name.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        if value == .image {
            guard size <= UInt64(XauCodeEnvelope.maxFileBytes - 16), duration == nil,
                  single == .viewOnce, allow_save == false, prepared != nil, open_count == 0 || open_count == 1
            else { return nil }
        } else {
            guard mode == nil, allow_save == nil, open_count == nil, prepared == nil,
                  (value == .file ? duration == nil : duration == 0) else { return nil }
        }
        return value
    }
}
