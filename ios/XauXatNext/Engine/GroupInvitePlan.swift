import Foundation

/// The indexes are meaningful only with the exact ordered set of direct
/// handles supplied by this account. Never join two lists by display name.
struct GroupInvitePlan: Decodable, Equatable, Sendable {
    enum State: String, Decodable, Sendable {
        case eligible, unavailable, member, queued, ready, retry, sending, sent, delivered, expired

        var label: String {
            switch self {
            case .eligible: return "Disponível"
            case .unavailable: return "Indisponível"
            case .member: return "Já é membro"
            case .queued: return "Em espera"
            case .ready: return "A preparar"
            case .retry: return "A retomar"
            case .sending: return "A enviar"
            case .sent: return "Enviado"
            case .delivered: return "Entregue"
            case .expired: return "Expirado"
            }
        }

        var cancellable: Bool { self == .queued || self == .ready }
    }

    let memberLimit: Int
    let occupied: Int
    let remaining: Int
    let queuedCount: Int
    let batch: String?
    let role: String?
    let expiresAt: Int64?
    let states: [State]
    let members: [String?]

    func validated(count: Int) throws -> Self {
        let maximum = XauPlusAccess.plusGroupMembers
        guard (0...maximum).contains(count), count == states.count, members.count == count,
              memberLimit == XauPlusAccess.freeGroupMembers || memberLimit == maximum,
              (1...maximum).contains(occupied), (0..<maximum).contains(queuedCount),
              occupied + queuedCount <= maximum,
              (0...max(0, memberLimit - occupied - queuedCount)).contains(remaining),
              queuedCount == 0 || (batch?.isEmpty == false && role.flatMap(GroupResponse.InviteRole.init(rawValue:)) != nil),
              expiresAt == nil || GroupInvitation.date(expiresAt) != nil
        else { throw PairedFailure.invalid }
        return self
    }

    /// Only a still-authorized slot can start a new invitation. A retry
    /// identifies a particular reservation and preserves its first deadline.
    func dispatch(room: GroupResponse.Room, index: Int, reserved: GroupResponse.Member? = nil,
                  now: Date = Date()) -> GroupCommand? {
        guard room.hasBatch, states.indices.contains(index), members.indices.contains(index) else { return nil }
        switch states[index] {
        case .ready:
            guard occupied < memberLimit, let batch, !batch.isEmpty, queuedCount > 0, let role,
                  GroupResponse.InviteRole(rawValue: role) != nil, GroupInvitation.valid(expiresAt, now: now)
            else { return nil }
            return GroupCommand(op: "group_invite", id: room.id, role: role, expiresAt: expiresAt, batch: batch)
        case .retry:
            guard let reserved, !reserved.id.isEmpty, reserved.id == members[index],
                  reserved.revocable, reserved.phase == "offering",
                  GroupResponse.InviteRole(rawValue: reserved.role) != nil,
                  GroupInvitation.valid(reserved.inviteExpiresAt, now: now) else { return nil }
            return GroupCommand(op: "group_invite", id: room.id, role: reserved.role,
                                member: reserved.id, expiresAt: reserved.inviteExpiresAt)
        default: return nil
        }
    }

    func authorize(_ selection: GroupInvitation.Selection, indexes: [Int]) throws -> GroupCommand {
        guard selection.pending == nil, batch == nil, queuedCount == 0, !indexes.isEmpty,
              indexes.count <= remaining, Set(indexes).count == indexes.count,
              indexes.allSatisfy({ states.indices.contains($0) && states[$0] == .eligible }),
              GroupInvitation.valid(selection.expiresAt) else { throw PairedFailure.refused }
        return GroupCommand(op: "group_invite_batch", id: selection.room, role: selection.role.rawValue,
                            expiresAt: selection.expiresAt)
    }
}
