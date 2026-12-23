import Combine
import Foundation
import UIKit

// The Rust ABI admits eight live clients, one per folder. Discover only this
// profile's known accounts. Missing slots stay dormant until "+"/QR is tapped.
enum XauContactSlots {
    static let count = 8

    // A Next invitation is always a full link. Compare its queue as well
    // as the link, so the HTTPS spelling and query order do not matter.
    // The Rust parser still validates every external invitation.
    static func owns(_ link: String, pending: [String]) -> Bool {
        if pending.contains(link) { return true }
        func queue(_ raw: String) -> String? {
            guard let query = raw.range(of: "#/?") else { return nil }
            for field in raw[query.upperBound...].split(separator: "&") {
                let pair = field.split(separator: "=", maxSplits: 1)
                guard pair.count == 2, pair[0].removingPercentEncoding == "smp",
                      let address = pair[1].removingPercentEncoding,
                      address.hasPrefix("smp://") else { continue }
                // All full queues carry the operator pin and sender ID.
                // Host aliases, default port and trailing slash are not identity.
                let components = address.dropFirst(6).prefix { $0 != "#" }
                    .split(separator: "/", omittingEmptySubsequences: true)
                guard components.count == 2, let separator = components[0].firstIndex(of: "@") else { continue }
                let pin = components[0][..<separator].prefix { $0 != "=" }
                let sender = components[1].prefix { $0 != "=" }
                guard !pin.isEmpty, !sender.isEmpty else { continue }
                return String(pin) + "/" + String(sender)
            }
            return nil
        }
        guard let target = queue(link) else { return false }
        return pending.contains { queue($0) == target }
    }

    static func slot(profile: UUID, position: Int) -> LocalThreadSlot {
        precondition((0..<count).contains(position))
        // Preserve the profile-scoped address from the first single-chat build.
        let suffix = position == 0 ? "" : ".\(position)"
        return LocalThreadSlot(account: "profile-\(profile.uuidString)\(suffix)", paired: true)
    }
}

@MainActor
final class XauConversations: ObservableObject {
    let groups = XauGroups()
    let access: PairedAccess?
    // Keep the receiver of an archived thread alive. All ordinary UI routes,
    // badges, shortcuts and selection operate on the filtered sessions only.
    @Published private var members: [PairedConversation] = []
    var sessions: [PairedConversation] { members.filter { !$0.isArchived } }
    @Published private(set) var restoring = true
    private var activeProfile: UUID?
    private var epoch = UUID()
    private var observations = Set<AnyCancellable>()

    init(access: PairedAccess? = PairedAccess.bundled()) {
        self.access = access
    }

    var unreadCount: Int {
        sessions.reduce(0) { $0 + $1.mute.badge(unread: $1.unreadCount, locked: $1.isConversationLocked) }
    }
    var connected: Bool { sessions.contains { $0.connected } }

    func owns(_ link: String) -> Bool {
        XauContactSlots.owns(link, pending: sessions.compactMap {
            guard let item = $0.snapshot, item.phase == .inviting else { return nil }
            return item.link
        })
    }

    func lock() {
        groups.lock()
        epoch = UUID()
        observations.removeAll()
        members.forEach {
            $0.closeSheet()
            $0.applyArchive(ConversationArchive())
        }
        members = []
        activeProfile = nil
        restoring = true
    }

    private func ready(_ profile: XauProfile) -> Bool {
        guard profile.name != nil, profile.slotID != nil, !Task.isCancelled,
              UIApplication.shared.applicationState == .active,
              UIApplication.shared.isProtectedDataAvailable else { return false }
        return access.map { profile.isApproved($0) } ?? true
    }

    /// Archive and PIN govern access to messages. Existing normal contacts
    /// keep their negotiated sharing policy independent of list visibility.
    func profileRecipients(for profile: XauProfile) -> Set<DirectIdentity>? {
        guard !restoring, activeProfile == profile.slotID, ready(profile) else { return nil }
        return ProfileDestination.resolve(members.map { $0.profileDestination(of: profile) })
    }

    func activate(_ profile: XauProfile) async {
        guard ready(profile), let id = profile.slotID else { return }
        if activeProfile != id {
            lock()
            activeProfile = id
            groups.$rooms.map { $0.reduce(0) { $0 + $1.unread } }.removeDuplicates().dropFirst()
                .sink { [weak self] _ in self?.objectWillChange.send() }
                .store(in: &observations)
            members = (0..<XauContactSlots.count).map { index in
                let session = PairedConversation(access: access)
                session.bind(to: id, position: index, source: profile)
                profile.$publication.removeDuplicates { $0?.revision == $1?.revision }
                    .dropFirst().sink { [weak session] publication in
                        session?.profileChanged(publication)
                    }.store(in: &observations)
                observe(session)
                return session
            }
            // The first value is delivered synchronously, before any
            // snapshot or unread marker can be restored.
            profile.$archive.sink { [weak self, weak profile] value in
                guard let self, self.activeProfile == id, profile?.slotID == id else { return }
                self.members.forEach { $0.applyArchive(value) }
                self.objectWillChange.send()
            }.store(in: &observations)
        }
        let current = UUID()
        epoch = current
        restoring = true
        // Serial opening avoids simultaneous large history buffers at unlock.
        for (position, session) in members.enumerated() {
            guard current == epoch, ready(profile) else { return }
            if session.stage == .permission {
                // Without operator access this checks only the local slot
                // index. An occupied but unopened slot remains unresolved.
                await session.restore(required: position == 0)
            } else if access != nil, session.stage == .locked {
                await session.reopen()
            }
        }
        guard current == epoch, ready(profile) else { return }
        restoring = false
        if let access {
            await groups.activate(id, access: access)
        }
        guard current == epoch, ready(profile) else { return }
        // A previous process may have retired a slot between committing a
        // contact removal and pruning the local publication. An unreadable
        // session is not evidence that the contact has been removed.
        if access != nil, let publication = profile.publication, let revision = publication.revision,
           let eligible = profileRecipients(for: profile) {
            await profile.discardProfile(publication.destinations.subtracting(eligible), revision: revision)
        }
    }

    func canArchive(_ chat: PairedConversation, entry: ConversationArchive.Entry,
                    profile: XauProfile) -> Bool {
        activeProfile != nil && activeProfile == profile.slotID && ready(profile)
            && sessions.contains(where: { $0 === chat }) && chat.archiveTarget == entry
    }

    func archivedChat(_ entry: ConversationArchive.Entry, grant: UUID,
                      profile: XauProfile) -> PairedConversation? {
        guard activeProfile == profile.slotID, profile.managesArchive(grant),
              profile.archive.entries.contains(entry), ready(profile) else { return nil }
        return members.first { $0.isArchived && $0.archiveTarget == entry }
    }

    // Only an empty, opened slot or one known to be unused can be reserved.
    // Failures and missing histories must remain visible for explicit recovery.
    func available() -> PairedConversation? {
        guard !restoring else { return nil }
        return sessions.first { $0.stage == .ready && $0.snapshot == nil && !$0.busy }
            ?? sessions.first { $0.stage == .permission }
    }

    func prepare(_ session: PairedConversation, profile: XauProfile) async {
        guard ready(profile), profile.slotID == activeProfile, access != nil,
              sessions.contains(where: { $0 === session }), session.stage == .permission else { return }
        await session.restore(required: true)
    }

    private func observe(_ session: PairedConversation) {
        // Draft text updates belong to the composer, not the entire tab view.
        session.$snapshot.dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &observations)
        session.$unreadCount.removeDuplicates().dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &observations)
        session.$mute.removeDuplicates().dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &observations)
        session.$stage.removeDuplicates().dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &observations)
        session.$connected.removeDuplicates().dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &observations)
    }
}
