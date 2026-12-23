import Foundation

enum GroupInvitation {
    static func date(_ seconds: Int64?) -> Date? {
        guard let seconds, (1...253_402_300_799).contains(seconds) else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    // Missing means unlimited. Reject malformed or elapsed explicit dates.
    static func valid(_ seconds: Int64?, now: Date = Date()) -> Bool {
        guard seconds != nil else { return true }
        return date(seconds).map { $0 > now } == true
    }

    static func detail(_ seconds: Int64?) -> String {
        guard let seconds else { return "Sem prazo" }
        guard let date = date(seconds), date > Date() else { return "Convite expirado" }
        return "Expira a \(date.formatted(date: .abbreviated, time: .standard))"
    }

    /// Freeze the exact deadline once the contact has been chosen. Reopening
    /// the send prompt or resuming an existing offer must never extend it.
    struct Selection: Equatable, Sendable {
        let account: UUID
        let session: UUID
        let room: String
        let title: String
        let role: GroupResponse.InviteRole
        let pending: GroupResponse.Member?
        let expiresAt: Int64?
        var classic = false

        func command(owner: UUID?, ticket: UUID, current: GroupResponse.Room?,
                     members: [GroupResponse.Member], now: Date = Date()) throws -> GroupCommand {
            guard account == owner, session == ticket, let current, room == current.id,
                  current.textOnly == classic, !current.departing,
                  !classic || (current.role == "owner" && (role == .member || role == .observer) && expiresAt == nil),
                  title.utf8.elementsEqual(current.title.utf8),
                  GroupInvitation.valid(expiresAt, now: now),
                  current.pendingMember(in: members, now: now) == pending else { throw PairedFailure.refused }
            if let pending {
                guard pending.role == role.rawValue, expiresAt == pending.inviteExpiresAt else {
                    throw PairedFailure.refused
                }
            } else if !current.mayInvite { throw PairedFailure.refused }
            return GroupCommand(op: "group_invite", id: room, role: role.rawValue, expiresAt: expiresAt)
        }
    }

    struct Revocation: Identifiable, Sendable {
        let id = UUID()
        let account: UUID
        let session: UUID
        let room: String
        let member: GroupResponse.Member

        func command(owner: UUID?, ticket: UUID, selected: String?,
                     members: [GroupResponse.Member]) throws -> GroupCommand {
            guard account == owner, session == ticket, room == selected, member.revocable,
                  members.first(where: { $0.id == member.id }) == member else { throw PairedFailure.refused }
            return GroupCommand(op: "group_revoke_invite", id: room, member: member.id)
        }
    }
}

extension GroupResponse.Offer {
    func hasExpired(now: Date = Date()) -> Bool {
        expired == true || !GroupInvitation.valid(expiresAt, now: now)
    }

    var mayJoin: Bool { available && !hasExpired() }
    var mayDecline: Bool { !approved || hasExpired() }

    // The approval belongs to this offer and this tap. Even when a previous
    // join was interrupted, require a fresh choice on the confirmation sheet.
    func join(as name: String?, acceptingClassic: Bool) throws -> GroupCommand {
        guard mayJoin, !token.isEmpty, (classic == true) == acceptingClassic
        else { throw PairedFailure.refused }
        var command = try GroupCommand.join(token: token, as: name)
        if acceptingClassic { command.acceptClassic = true }
        return command
    }
}

extension GroupResponse.Member {
    var revocable: Bool {
        canRevoke == true && !id.isEmpty && !isMe && !isCreator && removing != true &&
        (phase == "offering" || phase == "rejected")
    }
}

extension GroupResponse.Room {
    func pendingMember(in members: [GroupResponse.Member], now: Date = Date()) -> GroupResponse.Member? {
        guard !departing, role == "owner",
              members.contains(where: { $0.isMe && $0.isCreator }) else { return nil }
        return members.first {
            $0.phase == "offering" && !$0.isMe && !$0.id.isEmpty && $0.canRevoke != false &&
            GroupInvitation.valid($0.inviteExpiresAt, now: now)
        }
    }
}
