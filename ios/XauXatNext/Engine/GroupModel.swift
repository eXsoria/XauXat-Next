import Foundation

struct GroupCommand: Encodable, Sendable {
    let op: String
    var id: String?
    var name: String?
    var contact: Int64?
    var role: String?
    var token: String?
    var text: String?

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
        }
        let id: String
        let phase: Phase
        let name: String?
        let role: String?
        let memberCount: Int?
        let canPost: Bool
        let canInvite: Bool
        var title: String { name ?? "Grupo indisponível" }
        var writable: Bool { phase == .connected && canPost }
        var mayInvite: Bool { canInvite && (phase == .ready || phase == .connected) }
        var mayRetryInvite: Bool { phase == .offering && role == "owner" }
        var connectingMembers: Bool { phase == .connected && !canPost && role != "observer" }
        var needsNetwork: Bool {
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
            case .closed: return "Grupo encerrado"
            case .recovery, .unavailable: return "Não foi possível abrir o grupo."
            }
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
        guard !clean.isEmpty, clean.unicodeScalars.count <= 50,
              clean.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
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
