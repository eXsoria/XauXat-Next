import Foundation

/// A single catalogue, with independent queues even when two room IDs
/// happen to coincide. Never construct commands from user-provided prefixes.
enum XauCatalogueQueue: Hashable, Sendable {
    case group(String), vault(String)

    var poll: GroupCommand {
        switch self {
        case .group(let id): return .init(op: "group_poll", id: id)
        case .vault(let id): return .init(op: "vault_poll", id: id)
        }
    }

    var flush: GroupCommand {
        switch self {
        case .group(let id): return .init(op: "group_flush", id: id)
        case .vault(let id): return .init(op: "vault_flush", id: id)
        }
    }
}

enum SharedVault {
    /// Bind an open action to this exact account, vault, PIN session and
    /// file. A later selection with the same row ID grants no access.
    struct FileSource: Identifiable {
        let account: UUID
        let room: String
        let session: UUID
        let row: GroupResponse.Row
        var id: String { row.id }

        func resolve(account: UUID, room: String, session: UUID,
                     rows: [GroupResponse.Row]) -> GroupResponse.Row? {
            guard self.account == account, self.room == room, self.session == session,
                  !id.isEmpty, let file = row.file, file.available,
                  let current = rows.first(where: { $0.id == id }),
                  current.sameRevision(as: row), current.file == file else { return nil }
            return current
        }
    }

    // The list needs a title and routing metadata, never a note or author.
    struct List: Decodable, Sendable { let groups: [Room] }
    struct Room: Decodable, Equatable, Identifiable, Sendable {
        let id: String
        let name: String?
        let role: String?
        let phase: GroupResponse.Room.Phase
        let canPost: Bool
        let canInvite: Bool
        let cleanupPending: Bool?
        let unreadCount: Int?
        var title: String { name ?? "Cofre partilhado" }
        var writable: Bool { phase == .connected && canPost }
        var mayInvite: Bool { role == "owner" && canInvite && (phase == .ready || phase == .connected) }
        var draining: Bool { cleanupPending == true || phase == .leaving || phase == .closing }
        var receiving: Bool {
            switch phase {
            case .offering, .joining, .confirming, .connected: return true
            default: return false
            }
        }

        func mayResume(_ members: [GroupResponse.Member]) -> Bool {
            role == "owner" && receiving && members.contains { $0.isMe && $0.isCreator } &&
                members.contains { !$0.isMe && $0.role == "member" && $0.phase == "offering" }
        }

        var detail: String {
            switch phase {
            case .ready: return "Convidar membros"
            case .offering: return "Convite enviado"
            case .joining, .confirming: return "A estabelecer ligação…"
            case .connected: return writable ? "Cofre partilhado" : "A ligar os membros…"
            case .rejected: return "Convite recusado"
            case .leaving: return "A sair do cofre…"
            case .closing: return "A encerrar o cofre…"
            case .left: return "Saíste do cofre"
            case .deleted, .closed: return "Cofre encerrado"
            case .unavailable, .recovery: return "Cofre indisponível"
            }
        }
    }

    static func create(id: String, title: String, name: String?) throws -> GroupCommand {
        guard let name, let owner = GroupResponse.cleanName(name), let title = GroupResponse.cleanName(title) else {
            throw PairedFailure.invalid
        }
        return GroupCommand(op: "vault_create", id: id, name: title, ownerName: owner)
    }

    static func decide(_ offer: GroupResponse.Offer, joining: Bool, name: String?) throws -> GroupCommand {
        guard !offer.token.isEmpty else { throw PairedFailure.invalid }
        guard joining else {
            guard !offer.approved else { throw PairedFailure.refused }
            return GroupCommand(op: "vault_decline", token: offer.token)
        }
        guard offer.available, offer.role == "member", let name, let value = GroupResponse.cleanName(name) else {
            throw PairedFailure.refused
        }
        return GroupCommand(op: "vault_join", name: value, token: offer.token)
    }

    static func valid(_ text: String) -> Bool {
        text.utf8.count <= 12_000 && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !XauHistory.Message.protectedContent(text)
    }

    static let notice = "Todos precisam do XauXat Plus. Os membros veem o teu nome, as notas e os ficheiros que partilhares. Sair, apagar a conta ou desinstalar a app não elimina as cópias guardadas pelos outros membros."
}
