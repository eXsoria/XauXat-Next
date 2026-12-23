import Foundation

/// One reusable address per unlocked identity. Peer input is displayed only
/// after validation. The local request id (never the name) selects a reply.
struct AddressInbox: Decodable, Sendable {
    enum Phase: String, Decodable, Sendable { case absent, active, revoking }

    struct Request: Decodable, Sendable, Identifiable {
        let id: String
        let name: String
        let image: String?
        var bio: String?
        var description: String?
        var details: ProfileDetails { ProfileDetails.received(bio: bio, description: description) }
    }

    let phase: Phase
    let id: String?
    let link: String?
    let requests: [Request]

    static func read(_ bytes: Data) throws -> Self {
        guard !bytes.isEmpty, bytes.count <= 1_048_576 else { throw PairedFailure.invalid }
        let value = try JSONDecoder().decode(Self.self, from: bytes)
        func token(_ id: String?) -> Bool {
            guard let id, id.utf8.count == 44, let data = Data(base64Encoded: id) else { return false }
            return data.count == 32 && data.base64EncodedString() == id
        }
        guard value.phase == .absent ? value.id == nil : token(value.id) else { throw PairedFailure.invalid }
        if value.phase == .active {
            guard let link = value.link, link.hasPrefix("simplex:/contact#/?"), PersonalAddress.matches(link),
                  value.requests.count <= 32 else { throw PairedFailure.invalid }
            var seen = Set<String>()
            for entry in value.requests {
                guard token(entry.id), entry.id != value.id, seen.insert(entry.id).inserted,
                      ProfileName.valid(entry.name, legacy: true),
                      entry.image?.utf8.count ?? 0 <= 12_500 else { throw PairedFailure.invalid }
            }
        } else if value.link != nil || !value.requests.isEmpty {
            throw PairedFailure.invalid
        }
        return value
    }

    func request(_ id: String) -> Request? {
        phase == .active ? requests.first(where: { $0.id == id }) : nil
    }

    enum Change: Sendable {
        case create, decline(String), delete(String), revoke(String)
    }

    func command(for change: Change) -> [String: String]? {
        switch change {
        case .create where phase == .absent: ["op": "address_create"]
        case .decline(let requestID) where request(requestID) != nil:
            ["op": "address_decline", "id": requestID]
        case .delete(let value) where phase == .active && id == value:
            ["op": "address_delete", "id": value]
        case .revoke(let value) where phase == .revoking && id == value:
            ["op": "address_revoke"]
        default: nil
        }
    }
}
