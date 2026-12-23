import Foundation

extension GroupResponse {
    // Catalogue responses use convertFromSnakeCase. Keep the restrictions
    // that the direct conversation's decoder reads as allow_save, etc.
    struct Attachment: Decodable, Equatable, Sendable {
        let name: String
        let kind: String
        let size: UInt64
        let ready: Bool
        let cancelled: Bool
        let preview: String?
        let duration: Int?
        let mode: String?
        let allowSave: Bool?
        let openCount: Int?
        let prepared: Bool?
        let codeLock: String?

        var value: ConversationAttachment {
            ConversationAttachment(name: name, kind: kind, size: size, ready: ready, cancelled: cancelled,
                                   preview: preview, duration: duration, mode: mode, allow_save: allowSave,
                                   open_count: openCount, prepared: prepared, code_lock: codeLock)
        }
    }
}

extension GroupResponse.Row {
    var file: ConversationAttachment? {
        guard !hidden, let file = attachment?.value, file.supported, !file.largeDocument, !file.restricted,
              !XauHistory.Message.protectedContent(text) else { return nil }
        return file
    }
}

extension GroupResponse.Room.Phase {
    var canReadFiles: Bool {
        switch self {
        case .connected, .ready, .offering: return true
        default: return false
        }
    }
}

extension XauCatalogueQueue {
    struct Upload: Encodable, Sendable {
        let op: String
        let id: String
        let name: String
        let file: File

        struct File: Encodable, Sendable {
            let name: String
            let kind: String
            let caption: String
            let data: Data
            let preview: String?
            let duration: Int?
            let transfer: UUID
        }
    }

    func upload(_ file: XauPickedAttachment, caption: String, as name: String, transfer: UUID) throws -> Upload {
        guard let author = GroupResponse.cleanName(name), file.single == nil, !file.allowSave else {
            throw PairedFailure.invalid
        }
        let checked = try ConversationAttachment.upload(file, caption: caption)
        let data = Upload.File(name: checked.name, kind: checked.kind, caption: checked.caption, data: checked.data,
                               preview: checked.preview, duration: checked.duration, transfer: transfer)
        switch self {
        case .group(let room): return Upload(op: "group_attach", id: room, name: author, file: data)
        case .vault(let room): return Upload(op: "vault_attach", id: room, name: author, file: data)
        }
    }

    func download(_ row: GroupResponse.Row, transfer: UUID) throws -> [String: String] {
        guard row.file?.available == true, !row.id.isEmpty else { throw PairedFailure.refused }
        let op: String, room: String
        switch self {
        case .group(let id): op = "group_attachment"; room = id
        case .vault(let id): op = "vault_attachment"; room = id
        }
        return ["op": op, "id": room, "row": row.id, "transfer": transfer.uuidString]
    }
}
