import Foundation

struct GroupCommand: Encodable, Sendable {
    let op: String
    var id: String?
    var name: String?
    var contact: Int64?
    var role: String?
    var token: String?
    var text: String?
    var ownerName: String?
    var through: String?
    var action: String?
    var expected: String?

    private enum CodingKeys: String, CodingKey {
        case op, id, name, contact, role, token, text, through, action, expected
        case ownerName = "owner_name"
    }

    static func create(id: String, title: String, as name: String?) throws -> Self {
        guard let name, let owner = GroupResponse.cleanName(name),
              let title = GroupResponse.cleanName(title) else { throw PairedFailure.invalid }
        return Self(op: "group_create", id: id, name: title, ownerName: owner)
    }

    static func join(token: String, as name: String?) throws -> Self {
        guard let name, let confirmed = GroupResponse.cleanName(name) else { throw PairedFailure.invalid }
        return Self(op: "group_join", name: confirmed, token: token)
    }
}

enum GroupResponse {
    struct List: Decodable, Sendable { let groups: [Room] }
    struct Offers: Decodable, Sendable { let invitations: [Offer] }
    struct History: Decodable, Sendable {
        let id: String
        let rows: [Row]
        let members: [Member]?
        let leaveAction: String?
        let leaveToken: String?

        func departure(account: UUID, session: UUID) -> Departure? {
            guard let leaveAction, let action = Departure.Action(rawValue: leaveAction),
                  let token = leaveToken, !token.isEmpty, let me = members?.first(where: \.isMe),
                  me.isCreator == (action == .close) else { return nil }
            return Departure(account: account, room: id, session: session, action: action, expected: token)
        }
    }

    struct Departure: Equatable, Sendable {
        enum Action: String, Sendable { case leave, close }
        let account: UUID
        let room: String
        let session: UUID
        let action: Action
        let expected: String
        var title: String { action == .leave ? "Sair do grupo" : "Encerrar grupo" }
        var command: GroupCommand {
            GroupCommand(op: "group_leave", id: room, action: action.rawValue, expected: expected)
        }
    }

    enum InviteRole: String, CaseIterable, Identifiable, Sendable {
        case observer, member, moderator, admin, owner
        var id: String { rawValue }
        var title: String {
            switch self {
            case .observer: return "Observador"
            case .member: return "Membro"
            case .moderator: return "Moderador"
            case .admin: return "Administrador"
            case .owner: return "Proprietário"
            }
        }
    }

    struct Member: Decodable, Equatable, Identifiable, Sendable {
        let id: String
        let name: String?
        let role: String
        let phase: String
        let isMe: Bool
        let isCreator: Bool
        var displayName: String {
            if isMe { return name.map { "\($0) (tu)" } ?? "Tu" }
            return name ?? (phase == "offering" ? "Convidado" : "Membro")
        }
        var roleName: String {
            InviteRole(rawValue: role)?.title ?? (role == "author" ? "Autor" : "Membro")
        }
        var status: String? {
            switch phase {
            case "offering": return "Convite enviado"
            case "joining", "confirming", "announced": return "A estabelecer ligação…"
            case "rejected": return "Convite recusado"
            case "recovery": return "Ligação interrompida"
            case "closed": return "Ligação encerrada"
            case "left": return "Saiu do grupo"
            case "removed": return "Removido do grupo"
            default: return nil
            }
        }
    }

    struct Row: Decodable, Identifiable, Equatable, Sendable {
        let id: String
        let author: String
        let name: String?
        let text: String
        let outgoing: Bool
        let createdMs: UInt64?
        let brokerMs: UInt64?
        let state: String?
        let edited: Bool
        let deleted: Bool
        var date: Date? {
            (createdMs ?? brokerMs).map { Date(timeIntervalSince1970: Double($0) / 1000) }
        }
        var status: String? {
            guard outgoing, !deleted else { return nil }
            switch state {
            case "queued", "sending": return "A enviar…"
            case "uncertain": return "Envio por confirmar"
            case "cancelled": return "Cancelada"
            case "accepted": return "Enviada"
            default: return nil
            }
        }
    }

    struct Room: Decodable, Identifiable, Equatable, Sendable {
        enum Phase: String, Decodable, Sendable {
            case ready, offering, joining, confirming, connected, rejected, recovery, closed, unavailable
            case leaving, closing, left, deleted
        }
        let id: String
        let phase: Phase
        let name: String?
        let role: String?
        let memberCount: Int?
        let pendingCount: Int?
        let unreadCount: Int?
        let lastText: String?
        let lastName: String?
        let lastMs: UInt64?
        let lastOutgoing: Bool?
        let canPost: Bool
        let canInvite: Bool
        let cleanupPending: Bool?
        var unread: Int { phase == .unavailable ? 0 : max(0, unreadCount ?? 0) }
        var lastDate: Date? { lastMs.map { Date(timeIntervalSince1970: Double($0) / 1000) } }
        var preview: String {
            guard !departing, phase != .unavailable, let lastText, !lastText.isEmpty else { return detail }
            // The engine truncates the preview before the protected payload marker.
            let body = lastText.hasPrefix("🔒 XauXat protected content.") ? "🔒 Conteúdo protegido" : lastText
            if lastOutgoing == true { return "Tu: \(body)" }
            return lastName.map { "\($0): \(body)" } ?? body
        }
        var title: String { name ?? "Grupo indisponível" }
        var writable: Bool { phase == .connected && canPost }
        var mayInvite: Bool { canInvite && (phase == .ready || phase == .connected) }
        func pendingInvitation(in members: [Member]) -> InviteRole? {
            guard !departing, role == "owner", members.contains(where: { $0.isMe && $0.isCreator }),
                  let offering = members.first(where: { $0.phase == "offering" && !$0.isMe }) else { return nil }
            return InviteRole(rawValue: offering.role)
        }
        var connectingMembers: Bool { phase == .connected && !canPost && role != "observer" }
        var departing: Bool {
            phase == .leaving || phase == .closing || phase == .left || phase == .deleted || phase == .closed
        }
        var needsCleanup: Bool { cleanupPending == true || phase == .leaving || phase == .closing }
        var needsNetwork: Bool { needsCleanup || receivesMessages }
        var receivesMessages: Bool {
            switch phase {
            case .offering, .joining, .confirming, .connected: return true
            default: return false
            }
        }

        var detail: String {
            switch phase {
            case .ready: return "Convidar membros"
            case .offering: return "Convite enviado"
            case .joining, .confirming: return "A estabelecer ligação…"
            case .connected:
                if connectingMembers { return "A ligar os membros…" }
                if role == "observer" { return "Só leitura" }
                return memberCount.map { "\($0) membros" } ?? "Ligação estabelecida"
            case .rejected: return "Convite recusado"
            case .leaving: return "A sair do grupo…"
            case .closing: return "A encerrar o grupo…"
            case .left: return "Saíste do grupo"
            case .deleted, .closed: return "Grupo encerrado"
            case .recovery, .unavailable: return "Não foi possível abrir o grupo."
            }
        }
    }

    // The marker is scoped to the current account and presentation of one room.
    struct ReadTarget: Equatable, Sendable {
        let account: UUID
        let room: String
        let session: UUID
        let through: String

        func matches(account: UUID?, room: String?, session: UUID, rows: [Row]) -> Bool {
            self.account == account && self.room == room && self.session == session &&
            rows.contains { $0.id == through }
        }
    }

    struct Offer: Decodable, Identifiable, Equatable, Sendable {
        var id: String { token }
        let token: String
        let name: String?
        let role: String?
        let approved: Bool
        let available: Bool
    }

    static func groupID(_ id: UUID = UUID()) -> String {
        withUnsafeBytes(of: id.uuid) { Data($0).base64EncodedString() }
    }

    static func cleanName(_ name: String) -> String? {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.unicodeScalars.count <= 50, ProfileName.valid(clean) else { return nil }
        return clean
    }

    static func read<Value: Decodable>(_ type: Value.Type, fetch: (inout Data) throws -> Int64) throws -> Value {
        let limit = 16 * 1024 * 1024
        var capacity = 4096
        while true {
            var data = Data(count: capacity)
            defer { data.resetBytes(in: 0..<data.count) }
            let size = try fetch(&data)
            guard size > 0 else { throw PairedFailure.invalid }
            guard size <= Int64(limit) else { throw PairedFailure.full }
            if size > capacity {
                capacity = min(limit, max(2 * capacity, Int(size)))
                continue
            }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            return try decoder.decode(type, from: data.prefix(Int(size)))
        }
    }
}
