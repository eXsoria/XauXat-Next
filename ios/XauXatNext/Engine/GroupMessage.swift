import Foundation

extension GroupResponse.Room {
    var mayModerateMessages: Bool {
        phase == .connected && (role == "owner" || role == "admin" || role == "moderator")
    }
}

extension GroupResponse.Row {
    var hidden: Bool { deleted || marked == true || moderated == true }
    var revealable: Bool { marked == true && moderated != true }
    // The engine checks both roles and the current audience. Moderation is
    // independent of the window and posting permission for the author's edits.
    var moderatable: Bool { !outgoing && !hidden && canModerate == true }
    var placeholder: String { moderated == true ? "Mensagem moderada" : "Mensagem apagada" }
    var normalText: String? {
        guard !hidden, attachment == nil, !text.isEmpty, !XauHistory.Message.protectedContent(text) else { return nil }
        return text
    }
    var editable: Bool { outgoing && canEdit == true && forwarded != true && normalText != nil }
    var forwardable: Bool { canForward == true && !id.isEmpty && normalText != nil }
    var replyable: Bool { canReply == true && normalText != nil && !id.isEmpty }
    var quoteAuthor: String { outgoing ? "Tu" : (name ?? "Membro") }
    var retractable: Bool { outgoing && canDeleteEveryone == true && !hidden }

    // Swift strings can compare equal across distinct UTF-8 representations.
    // The engine compares the original bytes at commit, even for an edit.
    func sameRevision(as row: Self) -> Bool {
        id == row.id && author == row.author && outgoing == row.outgoing &&
        edited == row.edited && forwarded == row.forwarded && deleted == row.deleted && marked == row.marked &&
        moderated == row.moderated && attachment == row.attachment && text.utf8.elementsEqual(row.text.utf8)
    }
}

extension GroupResponse {
    struct Quote: Decodable, Equatable, Sendable {
        let row: String?
        let text: String?

        struct Preview: Equatable {
            let id: String
            let author: String
            let text: String
        }

        // The engine verifies the revision at reception. Names and navigation
        // always come from a visible row in this same group snapshot.
        func preview(in rows: [Row], for reply: Row) -> Preview? {
            guard reply.normalText != nil, let row, !row.isEmpty, row != reply.id,
                  let target = rows.first(where: { $0.id == row }), target.normalText != nil,
                  let text, !text.isEmpty, !XauHistory.Message.protectedContent(text) else { return nil }
            return Preview(id: row, author: target.quoteAuthor, text: text)
        }
    }

    struct MessageDetail: Decodable, Sendable {
        let text: String
        let previous: [String]
        let truncated: Bool
        let marked: Bool
    }

    struct MessageTarget: Identifiable, Equatable, Sendable {
        enum Action: String, Sendable {
            case edit, deleteLocal = "delete_local", deleteEveryone = "delete_everyone", moderate, versions, reveal
        }

        let account: UUID
        let room: String
        let session: UUID
        let row: Row
        var id: String { row.id }

        func current(account: UUID?, room: String?, session: UUID, rows: [Row]) -> Row? {
            guard self.account == account, self.room == room, self.session == session,
                  !id.isEmpty, let live = rows.first(where: { $0.id == id }),
                  live.sameRevision(as: row) else { return nil }
            return live
        }

        func reply(_ text: String, as name: String, live: Row) throws -> GroupCommand {
            guard row.replyable, live.replyable, row.sameRevision(as: live),
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  text.utf8.count <= 12_000, !XauHistory.Message.protectedContent(text) else {
                throw PairedFailure.refused
            }
            return GroupCommand(op: "group_post", id: room, name: name, text: text, expected: row.text, row: id)
        }

        func forward(live: Row, toGroup destination: String? = nil, as name: String? = nil) throws -> GroupCommand {
            guard row.forwardable, live.forwardable, row.sameRevision(as: live),
                  !room.isEmpty else { throw PairedFailure.refused }
            if let destination {
                guard !destination.isEmpty, let name, let author = GroupResponse.cleanName(name)
                else { throw PairedFailure.refused }
                return GroupCommand(op: "group_forward", id: destination, name: author,
                                    expected: row.text, row: id, sourceGroup: room)
            }
            return GroupCommand(op: "group_forward_to_contact", id: room, expected: row.text, row: id)
        }

        func canReplace(with text: String) -> Bool {
            row.editable && !text.utf8.elementsEqual(row.text.utf8) && text.utf8.count <= 12_000 &&
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !XauHistory.Message.protectedContent(text)
        }

        func command(_ action: Action, live: Row, text: String? = nil) throws -> GroupCommand {
            guard !id.isEmpty, row.sameRevision(as: live), (action == .edit) == (text != nil) else {
                throw PairedFailure.refused
            }
            switch action {
            case .edit:
                guard live.editable, let text, canReplace(with: text) else { throw PairedFailure.refused }
            case .deleteEveryone:
                guard row.retractable, live.retractable else { throw PairedFailure.refused }
            case .moderate:
                guard row.moderatable, live.moderatable else { throw PairedFailure.refused }
            case .deleteLocal: break
            case .versions:
                guard live.edited, live.normalText != nil else { throw PairedFailure.refused }
            case .reveal:
                guard live.revealable else { throw PairedFailure.refused }
            }
            return GroupCommand(op: "group_message", id: room, text: text, action: action.rawValue,
                                expected: row.hidden ? "" : row.text, row: id)
        }

        func accepts(_ response: MessageDetail, for action: Action) -> Bool {
            switch action {
            case .versions: return row.edited && !row.hidden && !response.marked &&
                response.text.utf8.elementsEqual(row.text.utf8)
            case .reveal: return row.revealable && response.marked && !response.text.isEmpty
            default: return false
            }
        }
    }
}
