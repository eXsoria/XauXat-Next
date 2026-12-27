import Combine
import Foundation
import UIKit

// One Rust client per direct history. A free position has no Swift session,
// identity, receiver or Tor subscription until "+" or QR is tapped.
enum XauContactSlots {
    // Even after a downgrade, keep every existing conversation accessible.
    static let count = XauPlusAccess.plusGroupMembers

    // Probe only this profile's existing addresses, including holes left
    // by older releases. A failed read requires recovery, never reuse.
    static func positions(profile: UUID) async -> [Int] {
        var stored: [Int] = []
        for position in 0..<count {
            if Task.isCancelled { return [] }
            let address = slot(profile: profile, position: position)
            if (try? await address.needsPairedRestore()) != false { stored.append(position) }
        }
        return stored
    }

    static func nextPosition(occupied: Set<Int>, archived: Set<Int>) -> Int? {
        (0..<count).first { !occupied.contains($0 + 1) && !archived.contains($0 + 1) }
    }

    // Compare the queue or short invitation identity as well as the
    // link, so the HTTPS spelling and query order do not matter.
    // The Rust parser still validates every external invitation.
    static func owns(_ link: String, pending: [String]) -> Bool {
        if pending.contains(link) { return true }
        if let target = XauInviteGuard.shortIdentity(link) {
            return pending.contains { XauInviteGuard.shortIdentity($0) == target }
        }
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
    let notifications = XauNotifications()
    let calls = XauVoiceCalls()
    let shares = XauIncomingShare()
    let access: PairedAccess?
    // Keep the receiver of an archived thread alive. All ordinary UI routes,
    // badges, shortcuts and selection operate on the filtered sessions only.
    @Published private var members: [PairedConversation] = []
    var sessions: [PairedConversation] { members.filter { !$0.isArchived } }
    @Published private(set) var restoring = true
    private var activeProfile: UUID?
    private weak var source: XauProfile?
    private var discovered = false
    private var epoch = UUID()
    private var observations = Set<AnyCancellable>()

    init(access: PairedAccess? = PairedAccess.bundled()) {
        self.access = access
    }

    var unreadCount: Int {
        sessions.reduce(0) { $0 + $1.mute.badge(unread: $1.unreadCount, locked: $1.isConversationLocked) }
    }
    var connected: Bool { groups.connected || sessions.contains { $0.connected } }

    func notificationContacts(for owner: UUID) -> [PairedConversation] {
        guard owner == activeProfile, owner == source?.slotID, !restoring else { return [] }
        // Never allocate an empty slot to create or remove a subscription.
        return members.sorted { $0.connected && !$1.connected }
    }

    func owns(_ link: String) -> Bool {
        if let own = groups.address.status?.link, XauContactSlots.owns(link, pending: [own]) { return true }
        return XauContactSlots.owns(link, pending: sessions.compactMap {
            guard let item = $0.snapshot, item.phase == .inviting else { return nil }
            return item.protectedLink ?? item.signedLink ?? item.link
        })
    }

    func lock() {
        calls.lock()
        clearSessions()
    }

    func suspend() {
        calls.suspend()
        clearSessions()
    }

    private func clearSessions() {
        shares.lock()
        notifications.lock()
        groups.lock()
        epoch = UUID()
        observations.removeAll()
        members.forEach {
            $0.closeSheet()
            $0.applyArchive(ConversationArchive())
        }
        members = []
        activeProfile = nil
        source = nil
        discovered = false
        restoring = true
    }

    /// The conversation of a call that kept only its audio opens now. The
    /// engine then tells the other side that the call is over.
    private func callEnded() {
        guard members.contains(where: { $0.waitsForCall }) else { return }
        members.forEach { $0.waitsForCall = false }
        if let source { Task { await activate(source) } }
    }

    private func ready(_ profile: XauProfile) -> Bool {
        guard profile.name != nil, profile.slotID != nil, !profile.transferring, !Task.isCancelled,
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
        // Before anything can stop this account from opening: a call of
        // another one never goes on under it.
        if let id = profile.slotID { calls.admit(id) }
        guard ready(profile), let id = profile.slotID else { return }
        if activeProfile != id || source !== profile {
            suspend()
            activeProfile = id
            source = profile
            groups.$connected.removeDuplicates().dropFirst()
                .sink { [weak self] _ in self?.objectWillChange.send() }
                .store(in: &observations)
            calls.$current.map { $0?.id }.removeDuplicates().dropFirst()
                .sink { [weak self] call in
                    self?.objectWillChange.send()
                    if call == nil { Task { @MainActor in self?.callEnded() } }
                }
                .store(in: &observations)
            groups.$rooms.map { $0.reduce(0) { $0 + $1.badge } }.removeDuplicates().dropFirst()
                .sink { [weak self] _ in self?.objectWillChange.send() }
                .store(in: &observations)
            // Each later session reads the latest archive before restoring.
            profile.$archive.sink { [weak self, weak profile] value in
                guard let self, self.activeProfile == id, profile?.slotID == id else { return }
                self.members.forEach { $0.applyArchive(value) }
                self.calls.changed()
                self.notifications.contactsChanged()
                self.objectWillChange.send()
            }.store(in: &observations)
        }
        let current = UUID()
        epoch = current
        restoring = true
        if !discovered {
            let positions = await XauContactSlots.positions(profile: id)
            guard current == epoch, ready(profile), profile.slotID == id else { return }
            members = positions.map { session(at: $0, owner: id, profile: profile, unused: false) }
            discovered = true
        }
        // Serial opening avoids simultaneous large history buffers at unlock.
        for session in members {
            guard current == epoch, ready(profile) else { return }
            if session.unused || session.waitsForCall { continue }
            if session.stage == .permission {
                // Recheck the index. A gap must not create a new identity
                // during restoration, even if it is the first position.
                await session.restore(required: false)
            } else if access != nil, session.stage == .locked {
                await session.reopen()
            }
        }
        guard current == epoch, ready(profile) else { return }
        restoring = false
        if let access {
            await groups.activate(id, access: access, directory: self)
        }
        guard current == epoch, ready(profile) else { return }
        notifications.activate(profile: profile, directory: self)
        shares.activate(profile: profile, directory: self)
        calls.activate(self, owner: id)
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
        XauProtectionAction.archive(hiding: true).allowed(by: .current)
            && activeProfile != nil && activeProfile == profile.slotID && ready(profile)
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
        guard !restoring, discovered, let id = activeProfile, let source,
              source.slotID == id, ready(source) else { return nil }
        if let opened = sessions.first(where: { $0.stage == .ready && $0.snapshot == nil && !$0.busy }) {
            return opened
        }
        let occupied = Set(members.filter { !$0.unused }.map(\.localNumber))
        let archived = Set(source.archive.entries.map(\.number))
        guard let position = XauContactSlots.nextPosition(occupied: occupied, archived: archived) else { return nil }
        if let empty = members.first(where: { $0.localNumber == position + 1 }) { return empty }
        let new = session(at: position, owner: id, profile: source, unused: true)
        members.insert(new, at: members.firstIndex { $0.localNumber > new.localNumber } ?? members.count)
        return new
    }

    func prepare(_ session: PairedConversation, profile: XauProfile) async {
        guard ready(profile), profile === source, profile.slotID == activeProfile, access != nil,
              sessions.contains(where: { $0 === session }), session.stage == .permission else { return }
        await session.restore(required: true)
    }

    private func session(at position: Int, owner: UUID, profile: XauProfile, unused: Bool) -> PairedConversation {
        let session = PairedConversation(access: access)
        session.bind(to: owner, position: position, source: profile, unused: unused)
        session.waitsForCall = XauCallPresence.waits(position: session.localNumber, owner: owner, call: calls.kept)
        session.applyArchive(profile.archive)
        profile.$publication.removeDuplicates { $0?.revision == $1?.revision }
            .dropFirst().sink { [weak session] publication in
                session?.profileChanged(publication)
            }.store(in: &observations)
        observe(session)
        return session
    }

    private func observe(_ session: PairedConversation) {
        session.$snapshot.map { $0?.call }.removeDuplicates().dropFirst()
            .sink { [weak self] _ in
                Task { @MainActor in self?.calls.changed() }
            }
            .store(in: &observations)
        // Read the new values on the next main turn, after @Published willSet.
        // Incoming messages alone should never restart a subscription pass.
        Publishers.Merge4(
            session.$mute.removeDuplicates().dropFirst().map { _ in () },
            session.$stage.removeDuplicates().dropFirst().map { _ in () },
            session.$connected.removeDuplicates().dropFirst().map { _ in () },
            session.$snapshot.map { [weak session] item in
                item?.phase == .active && item?.confirmationPending == false &&
                item?.contactDeleted == false && session?.isConversationLocked == false
            }.removeDuplicates().dropFirst().map { _ in () }
        ).sink { [weak self] _ in
            Task { @MainActor in self?.notifications.contactsChanged() }
        }.store(in: &observations)
        // Draft text updates belong to the composer, not the entire tab view.
        session.$snapshot.dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &observations)
        session.$unreadCount.removeDuplicates().dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &observations)
        session.$mute.removeDuplicates().dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &observations)
        session.$stage.removeDuplicates().dropFirst().sink { [weak self] _ in
            self?.objectWillChange.send()
            // A contact can lock or fail before the outgoing invitation
            // acquires an id. In that case the signal stays nil throughout.
            Task { @MainActor in self?.calls.changed() }
        }
            .store(in: &observations)
        session.$connected.removeDuplicates().dropFirst().sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &observations)
    }
}
