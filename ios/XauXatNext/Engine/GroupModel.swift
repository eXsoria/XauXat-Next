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
    var member: String?
    var row: String?
    var shortDescription: String?
    var welcome: String?
    var membersCanSend: Bool?
    var directMessages: String?
    var emoji: String?
    var sourceGroup: String?
    var direction: String?
    var expiresAt: Int64?
    var contacts: [Int64]?
    var batch: String?
    var memberLimit: Int?
    var reason: String?
    var comment: String?
    var report: String?
    var acceptClassic: Bool?
    var classic: Bool?

    private enum CodingKeys: String, CodingKey {
        case op, id, name, contact, role, token, text, through, action, expected, member, row, emoji
        case contacts, batch, reason, comment, report, classic
        case acceptClassic = "accept_classic"
        case memberLimit = "member_limit"
        case ownerName = "owner_name"
        case shortDescription = "short_description"
        case welcome
        case membersCanSend = "members_can_send"
        case directMessages = "direct_messages"
        case sourceGroup = "source_group"
        case direction
        case expiresAt = "expires_at"
    }

    static func create(id: String, title: String, as name: String?, classic: Bool = false) throws -> Self {
        guard let name, let owner = GroupResponse.cleanName(name),
              let title = GroupResponse.cleanName(title) else { throw PairedFailure.invalid }
        return Self(op: "group_create", id: id, name: title, ownerName: owner, classic: classic ? true : nil)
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
        var policy: Policy?
        var supportEnabled: Bool?
        var supportUnread: Int?

        func departure(account: UUID, session: UUID) -> Departure? {
            guard let leaveAction, let action = Departure.Action(rawValue: leaveAction),
                  let token = leaveToken, !token.isEmpty, let me = members?.first(where: \.isMe),
                  me.isCreator == (action == .close) else { return nil }
            return Departure(account: account, room: id, session: session, action: action, expected: token)
        }
    }

    struct Policy: Decodable, Equatable, Sendable {
        var name: String
        var shortDescription: String
        var welcome: String
        var membersCanSend: Bool
        let directMessages: String
        let expected: String?

        private enum CodingKeys: String, CodingKey {
            case name, shortDescription, welcome, membersCanSend, directMessages, expected
        }

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            name = try values.decode(String.self, forKey: .name)
            shortDescription = try values.decodeIfPresent(String.self, forKey: .shortDescription) ?? ""
            welcome = try values.decodeIfPresent(String.self, forKey: .welcome) ?? ""
            membersCanSend = try values.decode(Bool.self, forKey: .membersCanSend)
            directMessages = try values.decode(String.self, forKey: .directMessages)
            expected = try values.decodeIfPresent(String.self, forKey: .expected)
        }

        var validation: String? {
            if GroupResponse.cleanName(name) == nil { return "Usa um nome de grupo com até 50 caracteres." }
            if shortDescription.unicodeScalars.count > 160 || !Self.valid(shortDescription, multiline: false) {
                return "A descrição curta deve ter uma linha e até 160 caracteres."
            }
            if welcome.utf8.count > 4096 { return "A mensagem de boas-vindas é demasiado longa." }
            return Self.valid(welcome, multiline: true) ? nil : "Revê os caracteres da mensagem de boas-vindas."
        }

        private static func valid(_ value: String, multiline: Bool) -> Bool {
            value.unicodeScalars.allSatisfy {
                switch $0.value {
                case 10: return multiline
                case 0...31, 127...159, 0x061C, 0x200E, 0x200F, 0x2028...0x202E, 0x2066...0x2069: return false
                default: return true
                }
            }
        }
    }

    struct PolicySelection: Equatable, Sendable {
        let account: UUID
        let room: String
        let session: UUID
        let original: Policy

        var editable: Bool { original.expected?.isEmpty == false }

        func command(_ draft: Policy) throws -> GroupCommand {
            guard editable, original.expected == draft.expected, original.directMessages == draft.directMessages
            else { throw PairedFailure.refused }
            guard draft.validation == nil, let name = GroupResponse.cleanName(draft.name) else {
                throw PairedFailure.invalid
            }
            // In an ordinary group the posting switch does not change
            // authorisation to start a separate, private conversation.
            return GroupCommand(op: "group_update_profile", id: room, name: name,
                                expected: original.expected, shortDescription: draft.shortDescription,
                                welcome: draft.welcome, membersCanSend: draft.membersCanSend,
                                directMessages: original.directMessages)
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
        let assignableRoles: [String]?
        let canRemove: Bool?
        let actionToken: String?
        let removing: Bool?
        var inviteExpiresAt: Int64?
        var canRevoke: Bool?

        private var manageable: Bool {
            !isMe && !isCreator && phase == "connected" && removing != true &&
            !id.isEmpty && actionToken?.isEmpty == false
        }

        var choices: [InviteRole] {
            guard manageable, let assignableRoles else { return [] }
            return InviteRole.allCases.filter { $0.rawValue != role && assignableRoles.contains($0.rawValue) }
        }

        var removable: Bool { manageable && canRemove == true }
        var displayName: String {
            if isMe { return name.map { "\($0) (tu)" } ?? "Tu" }
            return name ?? (phase == "offering" ? "Convidado" : "Membro")
        }
        var roleName: String {
            InviteRole(rawValue: role)?.title ?? (role == "author" ? "Autor" : "Membro")
        }
        var status: String? {
            if removing == true { return "A remover…" }
            switch phase {
            case "offering": return GroupInvitation.valid(inviteExpiresAt) ? "Convite enviado" : "Convite expirado"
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

    /// Keep the exact member, account and roster revision that the person saw.
    /// In particular a member who rejoins has a new per-group identifier.
    struct MemberChange: Equatable, Identifiable, Sendable {
        enum Action: Equatable, Sendable {
            case role(InviteRole)
            case remove
        }
        let id = UUID()
        let account: UUID
        let room: String
        let session: UUID
        let member: Member
        let action: Action
        let token: String

        init?(account: UUID, room: String, session: UUID, member: Member, action: Action) {
            guard let token = member.actionToken, !token.isEmpty else { return nil }
            switch action {
            case .role(let role): guard member.choices.contains(role) else { return nil }
            case .remove: guard member.removable else { return nil }
            }
            self.account = account
            self.room = room
            self.session = session
            self.member = member
            self.action = action
            self.token = token
        }

        func matches(account: UUID?, room: String?, session: UUID, members: [Member]) -> Bool {
            self.account == account && self.room == room && self.session == session &&
            members.first(where: { $0.id == member.id }) == member
        }

        var command: GroupCommand {
            switch action {
            case .role(let role):
                return GroupCommand(op: "group_set_role", id: room, role: role.rawValue,
                                    expected: token, member: member.id)
            case .remove:
                return GroupCommand(op: "group_remove", id: room, expected: token, member: member.id)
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
        let canEdit: Bool?
        let canDeleteEveryone: Bool?
        let marked: Bool?
        let moderated: Bool?
        let canModerate: Bool?
        let canReply: Bool?
        let quote: Quote?
        let canReact: Bool?
        let reactionPending: Bool?
        let reactions: [GroupReaction]?
        let canForward: Bool?
        let forwarded: Bool?
        var attachment: Attachment?
        var canReport: Bool?
        var reportToSupport: Bool?
        var date: Date? {
            (createdMs ?? brokerMs).map { Date(timeIntervalSince1970: Double($0) / 1000) }
        }
        /// Whether the bubble may take the settled colour: anything received,
        /// and what a relay took. Pending, uncertain and cancelled do not.
        static func bubbleSent(outgoing: Bool, state: String?) -> Bool {
            guard outgoing else { return true }
            switch state {
            case "queued", "sending", "uncertain", "cancelled": return false
            default: return true
            }
        }
        var bubbleSent: Bool { Self.bubbleSent(outgoing: outgoing, state: state) }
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
        var queuedInvites: Int?
        var hasBatch: Bool { !textOnly && (queuedInvites ?? 0) > 0 && !departing }
        var postingRestricted: Bool?
        var classic: Bool?
        var textOnly: Bool { classic == true }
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
        var writable: Bool { phase == .connected && canPost && postingRestricted != true }
        var mayInvite: Bool {
            (!textOnly || role == "owner") && canInvite && (phase == .ready || phase == .connected)
        }
        func pendingInvitation(in members: [Member]) -> InviteRole? {
            guard let offering = pendingMember(in: members) else { return nil }
            return InviteRole(rawValue: offering.role)
        }
        var connectingMembers: Bool { phase == .connected && !canPost && role != "observer" && postingRestricted != true }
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
                if postingRestricted == true { return "Só os administradores podem enviar mensagens." }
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
        var expiresAt: Int64?
        var expired: Bool?
        var classic: Bool?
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
