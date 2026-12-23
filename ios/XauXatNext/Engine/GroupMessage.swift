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
        guard !hidden, !text.isEmpty, !XauHistory.Message.protectedContent(text) else { return nil }
        return text
    }
    var editable: Bool { outgoing && canEdit == true && normalText != nil }
    var retractable: Bool { outgoing && canDeleteEveryone == true && !hidden }

    // Swift strings can compare equal across distinct UTF-8 representations.
    // The engine compares the original bytes at commit, even for an edit.
    func sameRevision(as row: Self) -> Bool {
        id == row.id && author == row.author && outgoing == row.outgoing &&
        edited == row.edited && deleted == row.deleted && marked == row.marked &&
        moderated == row.moderated && text.utf8.elementsEqual(row.text.utf8)
    }
}

extension GroupResponse {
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
