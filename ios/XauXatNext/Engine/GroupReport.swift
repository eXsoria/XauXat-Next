// GroupReportDraft and ReportReason from XauXat 370. See ios/NOTICE.md.
import Foundation

extension GroupResponse {
    enum ReportReason: String, CaseIterable, Identifiable, Decodable, Sendable {
        case spam, content, community, profile, other
        var id: String { rawValue }
        var title: String {
            switch self {
            case .spam: return "Spam"
            case .content: return "Conteúdo impróprio"
            case .community: return "Violação das regras da comunidade"
            case .profile: return "Perfil impróprio"
            case .other: return "Outro motivo"
            }
        }

        static let limit = 1024
        func accepts(_ comment: String) -> Bool {
            comment.utf8.count <= Self.limit && !comment.contains("\0") &&
            !comment.contains("xauxat-code-lock:v1:") && !comment.contains("xauxat-code-lock-file:v1:") &&
            (self != .other || comment.contains { !$0.isWhitespace })
        }
    }

    /// The ticket, local member and role all have to survive until confirmation.
    /// A rejoined group or a new moderator gets a new view of the inbox.
    struct ReportScope: Equatable, Sendable {
        let account: UUID
        let room: String
        let session: UUID
        let member: String
        let role: InviteRole

        init?(account: UUID, room: Room, session: UUID, members: [Member]) {
            guard room.phase == .connected, !room.id.isEmpty,
                  let me = members.first(where: \.isMe), me.phase == "local",
                  !me.id.isEmpty, me.removing != true, room.role == me.role,
                  let role = InviteRole(rawValue: me.role) else { return nil }
            self.account = account
            self.room = room.id
            self.session = session
            self.member = me.id
            self.role = role
        }

        var moderating: Bool { role == .moderator || role == .admin || role == .owner }
        var title: String { moderating ? "Denúncias dos membros" : "As minhas denúncias" }

        func accepts(_ target: MessageTarget) -> Bool {
            account == target.account && room == target.room && session == target.session
        }

        func destination(for target: MessageTarget, live: Row, members: [Member]) -> ReportDestination? {
            guard accepts(target), !moderating, live.sameRevision(as: target.row),
                  let result = live.reportDestination, result == target.row.reportDestination,
                  let author = members.first(where: { $0.id == live.author }), !author.isMe,
                  author.phase == "connected", author.removing != true else { return nil }
            switch author.role {
            case "owner", "admin", "moderator": return result == .support ? result : nil
            case "author", "member", "observer": return result == .moderators ? result : nil
            default: return nil
            }
        }
    }

    enum ReportDestination: Equatable { case moderators, support }

    struct ReportDraft: Identifiable, Sendable {
        let id = UUID()
        let scope: ReportScope
        let target: MessageTarget
        let reason: ReportReason

        func command(comment: String, current: ReportScope?, live: Row) throws -> GroupCommand {
            guard current == scope, !scope.moderating, scope.accepts(target),
                  target.row.reportDestination == .moderators, live.reportDestination == .moderators,
                  target.row.sameRevision(as: live), reason.accepts(comment) else { throw PairedFailure.refused }
            return GroupCommand(op: "group_report", id: scope.room, expected: target.row.text, row: target.id,
                                reason: reason.rawValue, comment: comment)
        }
    }

    struct ReportList: Decodable, Equatable, Sendable {
        let reports: [Report]

        func validated(for scope: ReportScope) throws -> [Report] {
            guard reports.count <= 256, Set(reports.map(\.id)).count == reports.count,
                  reports.allSatisfy({ !$0.id.isEmpty && ($0.outgoing || scope.moderating) &&
                      $0.reason.accepts($0.comment) }) else { throw PairedFailure.refused }
            return reports
        }
    }

    struct Report: Identifiable, Equatable, Decodable, Sendable {
        let id: String
        let name: String?
        let outgoing: Bool
        let reason: ReportReason
        let comment: String
        let timeMs: UInt64?
        let state: String?
        let archived: Bool
        private let row: String?
        private let text: String?

        var date: Date? {
            guard let timeMs, timeMs <= 253_402_300_799_999 else { return nil }
            return Date(timeIntervalSince1970: Double(timeMs) / 1000)
        }

        var status: String? {
            guard outgoing else { return nil }
            switch state {
            case "queued", "sending": return "A enviar…"
            case "uncertain": return "Envio por confirmar"
            case "cancelled": return "Envio cancelado"
            case "accepted": return "Enviada"
            default: return nil
            }
        }

        // Never reconstruct evidence from a comment or a quoted author name.
        // Match the exact bytes again in the current authenticated local history.
        func original(in rows: [Row]) -> Row? {
            guard let row, !row.isEmpty, let text, let item = rows.first(where: { $0.id == row }),
                  item.normalText != nil, item.text.utf8.elementsEqual(text.utf8) else { return nil }
            return item
        }

        func moderation(in rows: [Row], scope: ReportScope) -> MessageTarget? {
            guard scope.moderating, !outgoing, !archived,
                  let item = original(in: rows), item.moderatable else { return nil }
            return .init(account: scope.account, room: scope.room, session: scope.session, row: item)
        }

        func archive(in scope: ReportScope) throws -> GroupCommand {
            guard !id.isEmpty, !archived, outgoing || scope.moderating else { throw PairedFailure.refused }
            return GroupCommand(op: "group_archive_report", id: scope.room, report: id)
        }
    }
}

extension GroupResponse.Row {
    var reportDestination: GroupResponse.ReportDestination? {
        guard !id.isEmpty, !outgoing, !hidden else { return nil }
        if reportToSupport == true { return canReport == true ? nil : .support }
        return canReport == true && normalText != nil ? .moderators : nil
    }
}
