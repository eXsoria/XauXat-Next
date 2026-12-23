import Foundation
import Combine
import UIKit

/// One local catalogue per unlocked account. Only the engine knows the
/// membership queues. A room continues receiving without its inviting chat.
@MainActor
final class XauGroups: ObservableObject {
    typealias Room = GroupResponse.Room

    @Published private(set) var rooms: [GroupListing] = []
    @Published private(set) var privacy: GroupPrivacy?
    private(set) var privacyPermit = ProfilePermit()
    private var catalogueRooms: [Room] = []
    private var catalogueRead = UUID()
    private var destination: GroupPrivacy.Route?
    @Published private(set) var history: [GroupResponse.Row] = []
    @Published private(set) var members: [GroupResponse.Member] = []
    @Published private(set) var supportUnread: Int?
    @Published private(set) var departure: GroupResponse.Departure?
    @Published private(set) var policy: GroupResponse.PolicySelection?
    @Published private(set) var connected = false
    @Published private(set) var opening = false
    @Published private(set) var busy = false
    @Published private(set) var failed = false
    @Published private(set) var owner: UUID?
    @Published private(set) var selected: String?

    private let local = PairedLane("group.local")
    private let outgoing = PairedLane("group.outgoing")
    private let checks = PairedLane("account.check")
    private let subscription = UUID()
    private var generation = UUID()
    private var openTicket = UUID()
    private var selectionTicket = UUID()
    private var inviteExpiry: Date?
    private var inviteTimer: Task<Void, Never>?
    private weak var directory: XauConversations?
    private var batchWorker: Task<Void, Never>?
    private var messagePermit = ProfilePermit()
    private var forwardingPermit: PairedConversation.ForwardPermit?
    private(set) lazy var vaults = XauSharedVaults(groups: self)
    let files = XauCatalogueFiles()
    let address = XauAddressInbox()
    var filesEnabled: Bool { access?.fileTransfersEnabled == true }
    private var readers: [XauCatalogueQueue: Task<Void, Never>] = [:]
    private var senders: [XauCatalogueQueue: Task<Void, Never>] = [:]
    private var requested = Set<XauCatalogueQueue>()
    private var catalogue: PairedEngine?
    private var access: PairedAccess?
    private var reading = UUID()
    private var plusChanges: AnyCancellable?

    init() {
        plusChanges = XauXatPlusEntitlements.shared.$access.map(\.hasAccess)
            .removeDuplicates().dropFirst().sink { [weak self] granted in
                self?.sharedVaultAccessChanged(granted)
            }
    }

    private func sharedVaultAccessChanged(_ granted: Bool) {
        if !granted {
            // Close the view and suspend only vault queues. Leave all
            // records, protections and ordinary group sessions intact.
            vaults.lock()
            for id in Set(readers.keys).union(senders.keys).union(requested) {
                guard case .vault = id else { continue }
                readers.removeValue(forKey: id)?.cancel()
                senders.removeValue(forKey: id)?.cancel()
                requested.remove(id)
            }
        } else if let catalogue {
            Task { @MainActor [weak self] in
                guard let self, self.ownsVaultEngine(catalogue) else { return }
                try? await self.vaults.reload(catalogue)
            }
        }
    }

    private var foreground: Bool {
        UIApplication.shared.applicationState == .active && UIApplication.shared.isProtectedDataAvailable
    }

    func lock() {
        address.lock()
        files.cancel()
        forwardingPermit?.revoke()
        forwardingPermit = nil
        vaults.lock()
        generation = UUID()
        openTicket = UUID()
        reading = UUID()
        deselect()
        stopWorkers()
        EmbeddedTor.shared.unsubscribe(subscription)
        catalogue?.close()
        catalogue = nil
        directory = nil
        access = nil
        owner = nil
        privacyPermit.revoke()
        privacyPermit = ProfilePermit()
        privacy = nil
        catalogueRooms = []
        rooms = []
        connected = false
        opening = false
        busy = false
        failed = false
    }

    func activate(_ id: UUID, access: PairedAccess, directory: XauConversations? = nil) async {
        guard foreground else { return }
        if owner != id {
            lock()
            owner = id
            self.access = access
        }
        if let directory { self.directory = directory }
        if catalogue == nil && !opening { try? await open(create: false) }
        startBatchWorker()
    }

    /// Use the account handle even on a fresh install with no contacts.
    /// Only the local catalogue may be created. No messaging queue is needed.
    func checkMessagingServer(for account: UUID) async throws {
        guard !Task.isCancelled, foreground, account == owner, access != nil else { throw PairedFailure.closed }
        let version = generation
        if catalogue == nil { try await open(create: true) }
        guard !Task.isCancelled, foreground, version == generation, let engine = catalogue
        else { throw PairedFailure.closed }
        if !connected {
            EmbeddedTor.shared.retry()
            for _ in 0..<120 {
                if connected || version != generation || !foreground { break }
                try await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        try Task.checkCancellation()
        guard foreground, version == generation, catalogue === engine, connected else { throw PairedFailure.blocked }
        try await checks.run { try engine.checkMessagingServer() }
        guard foreground, version == generation, catalogue === engine, connected else { throw PairedFailure.closed }
    }

    func retry() async {
        guard foreground, owner != nil, !busy, !opening else { return }
        if let catalogue {
            do { try await update(catalogue) }
            catch { if catalogue === self.catalogue { failed = true } }
            if catalogue === self.catalogue { try? await vaults.reload(catalogue) }
            EmbeddedTor.shared.retry(subscription)
        } else {
            try? await open(create: false)
        }
    }

    private func open(create: Bool) async throws {
        guard !opening, let owner, let access, foreground else { throw PairedFailure.closed }
        if catalogue != nil { return }
        opening = true
        let ticket = UUID()
        openTicket = ticket
        defer { if ticket == openTicket { opening = false } }
        let slots = LocalThreadSlot(account: "groups-\(owner.uuidString)", paired: true)
        do {
            if privacy == nil {
                let loaded = try await GroupPrivacy.restore(owner)
                guard openTicket == ticket, foreground else { throw PairedFailure.closed }
                privacy = loaded
            }
            if !create {
                let present = try await slots.hasStoredIdentity()
                if !present {
                    if openTicket == ticket { failed = false }
                    return
                }
            }
            let identity = try await slots.resolve()
            guard openTicket == ticket, foreground else { throw PairedFailure.closed }
            let result = try await local.run { () -> (PairedEngine, [Room]) in
                let engine = try PairedEngine(identity: identity, owner: owner, access: access, groupCatalogue: true)
                do {
                    if !engine.existing { try engine.groupWrite(GroupCommand(op: "group_init")) }
                    let list = try engine.groupRead(GroupCommand(op: "group_list"), as: GroupResponse.List.self)
                    return (engine, list.groups)
                } catch {
                    engine.close()
                    throw error
                }
            }
            guard openTicket == ticket, foreground else {
                result.0.close()
                throw PairedFailure.closed
            }
            let engine = result.0
            do { try await present(result.1, owner: owner) }
            catch { engine.close(); throw error }
            guard openTicket == ticket, foreground else { engine.close(); throw PairedFailure.closed }
            catalogue = engine
            failed = false
            address.bind(engine, owner: owner)
            EmbeddedTor.shared.subscribe(subscription) { [weak self, weak engine] route in
                guard let self, let engine, engine === self.catalogue else { return }
                self.stopWorkers()
                self.connected = engine.route(self.foreground ? route : nil)
                self.address.setConnected(self.connected)
                self.startWorkers()
            }
            try? await vaults.reload(engine)
        } catch {
            if openTicket == ticket { failed = true }
            throw error
        }
    }

    // Load the Keychain only when a new room first appears in this profile.
    // Keep every network worker running, including hidden rooms.
    private func present(_ next: [Room], owner: UUID) async throws {
        guard let state = privacy, state.owner == owner else { throw PairedFailure.closed }
        let read = UUID()
        catalogueRead = read
        let missing = Set(next.map(\.id)).subtracting(state.keys.keys)
        if !missing.isEmpty {
            let permit = privacyPermit
            let stamps = try await ConversationLockStore.shared.groupLocks(for: missing, owner: owner)
            guard read == catalogueRead else { return }
            guard privacyPermit === permit, var latest = privacy, latest.owner == owner, foreground else {
                throw PairedFailure.closed
            }
            for id in missing where latest.keys[id] == nil {
                let key = ConversationLock.Scope(owner: owner, group: id).account
                latest.keys[id] = key
                latest.locks[id] = stamps[id]
                if latest.archive?.entries.contains(key) == true { latest.hidden.insert(id) }
            }
            privacy = latest
        }
        if catalogueRooms != next {
            catalogueRooms = next
            publishRooms()
        }
    }

    private func publishRooms() {
        if let route = destination, !authorized(route) { deselect() }
        let visible = privacy?.listings(catalogueRooms) ?? []
        if rooms != visible { rooms = visible }
    }

    func protectedRooms(_ grant: GroupPrivacy.Grant) -> [GroupListing] {
        guard foreground, let privacy else { return [] }
        return privacy.listings(catalogueRooms, archived: grant)
    }

    func knownRoom(_ id: String) -> Bool {
        privacy?.keys[id] != nil && catalogueRooms.contains { $0.id == id }
    }

    func authorized(_ route: GroupPrivacy.Route) -> Bool {
        owner == route.owner && privacy?.accepts(route) == true && knownRoom(route.room)
    }

    func room(_ id: String) -> Room? {
        guard let privacy, privacy.keys[id] != nil else { return nil }
        if privacy.hidden.contains(id) || privacy.locks[id] != nil {
            guard let destination, destination.room == id, authorized(destination) else { return nil }
        }
        return catalogueRooms.first { $0.id == id }
    }

    func endProtectedAccess() {
        guard var privacy else { return }
        forwardingPermit?.revoke()
        privacyPermit.revoke()
        privacyPermit = ProfilePermit()
        privacy.session = UUID()
        self.privacy = privacy
        if destination?.protected == true { deselect() }
    }

    func didSetGroupLock(_ stamp: ConversationLock.Stamp?, room: String, owner: UUID) {
        guard var state = privacy, state.owner == owner else { return }
        forwardingPermit?.revoke()
        state.locks[room] = stamp
        privacy = state
        publishRooms()
    }

    func didSetGroupArchive(_ archive: GroupArchive, stamp: ConversationLock.Stamp, owner: UUID) {
        guard var state = privacy, state.owner == owner else { return }
        forwardingPermit?.revoke()
        state.updateArchive(archive, stamp: stamp)
        privacy = state
        publishRooms()
    }

    /// Opening the management screen may need an account catalogue but
    /// never creates a public address before the user has asked for one.
    func prepareAddress(for id: UUID) async throws {
        guard owner == id, foreground else { throw PairedFailure.closed }
        let ticket = generation
        if catalogue == nil { try await open(create: true) }
        guard generation == ticket, owner == id, foreground, let catalogue else { throw PairedFailure.closed }
        address.bind(catalogue, owner: id)
        address.setConnected(connected)
        await address.reload(clearWarning: true)
    }

    /// Notification registration shares the unlocked account root and its
    /// existing Tor route. A user with no rooms can still opt in explicitly.
    func notificationEngine(for id: UUID, create: Bool) async throws -> PairedEngine? {
        guard id == owner, foreground, access?.notifications != nil else { throw PairedFailure.closed }
        if catalogue == nil { try await open(create: create) }
        guard id == owner, foreground else { throw PairedFailure.closed }
        return catalogue
    }

    func sharedVaultEngine(owner account: UUID, create: Bool) async throws -> PairedEngine? {
        guard owner == account, foreground, PersonalVault.Plan.current == .plus else { throw PairedFailure.closed }
        let session = generation
        if catalogue == nil { try await open(create: create) }
        guard session == generation, owner == account, foreground,
              PersonalVault.Plan.current == .plus else { throw PairedFailure.closed }
        return catalogue
    }

    func ownsVaultEngine(_ engine: PairedEngine) -> Bool {
        foreground && catalogue === engine && owner != nil && PersonalVault.Plan.current == .plus
    }

    func vaultsChanged(_ engine: PairedEngine, flush id: String? = nil) {
        guard ownsVaultEngine(engine) else { return }
        startWorkers()
        if let id { flush(.vault(id)) }
    }

    func pendingInvite(in id: String) -> GroupResponse.InviteRole? {
        guard selected == id else { return nil }
        return room(id)?.pendingInvitation(in: members)
    }

    func pendingMember(in id: String) -> GroupResponse.Member? {
        guard selected == id else { return nil }
        return room(id)?.pendingMember(in: members)
    }

    var unreadCount: Int { rooms.reduce(0) { $0 + $1.badge } }

    @discardableResult
    func select(_ route: GroupPrivacy.Route) async -> UUID {
        deselect()
        let ticket = selectionTicket
        if foreground, let catalogue, authorized(route) {
            destination = route
            selected = route.room
            await loadHistory(catalogue)
        }
        return ticket
    }

    func deselect(_ ticket: UUID? = nil) {
        if let ticket, ticket != selectionTicket { return }
        if let selected { files.cancel(.group(selected)) }
        inviteTimer?.cancel()
        inviteTimer = nil
        inviteExpiry = nil
        messagePermit.revoke()
        messagePermit = ProfilePermit()
        selectionTicket = UUID()
        destination = nil
        selected = nil
        history = []
        members = []
        supportUnread = nil
        departure = nil
        policy = nil
    }

    private func loadHistory(_ engine: PairedEngine) async {
        guard let id = selected, foreground, engine === catalogue else { return }
        let ticket = selectionTicket
        let revision = UUID()
        reading = revision
        do {
            let response = try await local.run {
                try engine.groupRead(GroupCommand(op: "group_snapshot", id: id), as: GroupResponse.History.self)
            }
            guard ticket == selectionTicket, revision == reading, foreground, engine === catalogue,
                  response.id == id else { return }
            if history != response.rows || !zip(history, response.rows).allSatisfy({ $0.0.sameRevision(as: $0.1) }) {
                history = response.rows
            }
            let roster = response.members ?? []
            if members != roster { members = roster }
            let unread = response.supportEnabled == true ? response.supportUnread : nil
            if supportUnread != unread { supportUnread = unread }
            scheduleInvitationExpiry(roster, engine: engine, ticket: ticket)
            let current = owner.flatMap { account in
                response.policy.map { GroupResponse.PolicySelection(account: account, room: id, session: ticket, original: $0) }
            }
            if policy != current { policy = current }
            let next = owner.flatMap { response.departure(account: $0, session: ticket) }
            if departure != next { departure = next }
        } catch {
            if ticket == selectionTicket && revision == reading {
                departure = nil
                policy = nil
                failed = true
            }
        }
    }

    // Hidden rooms use their existing workers. An open room also needs a
    // refresh at the exact deadline, including when Tor is reconnecting.
    private func scheduleInvitationExpiry(_ roster: [GroupResponse.Member], engine: PairedEngine, ticket: UUID) {
        let now = Date()
        let deadline = roster.compactMap { member -> Date? in
            guard member.phase == "offering", let date = GroupInvitation.date(member.inviteExpiresAt),
                  date > now else { return nil }
            return date
        }.min()
        guard deadline != inviteExpiry else { return }
        inviteTimer?.cancel()
        inviteTimer = nil
        inviteExpiry = deadline
        guard let deadline else { return }
        inviteTimer = Task { [weak self, weak engine] in
            do { try await ConversationTimed.wait(until: deadline) } catch { return }
            guard let self, let engine, self.selectionTicket == ticket, self.catalogue === engine,
                  self.foreground, self.inviteExpiry == deadline else { return }
            self.inviteTimer = nil
            self.inviteExpiry = nil
            do { try await self.update(engine) }
            catch { if self.catalogue === engine { self.failed = true } }
        }
    }

    func updatePolicy(_ target: GroupResponse.PolicySelection, draft: GroupResponse.Policy) async throws {
        guard target == policy, target.account == owner, target.room == selected,
              target.session == selectionTicket, let current = room(target.room), current.role == "owner",
              !current.departing, !failed else { throw PairedFailure.refused }
        let command = try target.command(draft)
        try await change(command, as: target.account, policySelection: target)
    }

    func leave(_ target: GroupResponse.Departure) async throws {
        guard target == departure, target.account == owner, target.room == selected,
              target.session == selectionTicket, room(target.room)?.departing == false else {
            throw PairedFailure.refused
        }
        try await change(target.command, as: target.account)
        if target == departure { departure = nil }
    }

    func memberChange(_ action: GroupResponse.MemberChange.Action, for member: GroupResponse.Member,
                      in room: String, account: UUID) -> GroupResponse.MemberChange? {
        guard !busy, !failed, foreground, selected == room, owner == account,
              self.room(room)?.phase == .connected, members.contains(member) else { return nil }
        return GroupResponse.MemberChange(account: account, room: room, session: selectionTicket,
                                          member: member, action: action)
    }

    private func accepts(_ choice: GroupResponse.MemberChange) -> Bool {
        !failed && room(choice.room)?.phase == .connected &&
        choice.matches(account: owner, room: selected, session: selectionTicket, members: members)
    }

    func updateMember(_ choice: GroupResponse.MemberChange) async throws {
        guard accepts(choice) else { throw PairedFailure.refused }
        try await change(choice.command, as: choice.account, confirmation: choice)
    }

    func message(_ target: GroupResponse.MessageTarget) -> GroupResponse.Row? {
        guard foreground, !failed, room(target.room) != nil else { return nil }
        return target.current(account: owner, room: selected, session: selectionTicket, rows: history)
    }

    func messageDetail(_ target: GroupResponse.MessageTarget,
                       action: GroupResponse.MessageTarget.Action) async throws -> GroupResponse.MessageDetail {
        guard action == .versions || action == .reveal, let live = message(target),
              let engine = catalogue else { throw PairedFailure.refused }
        let request = try target.command(action, live: live)
        let permit = messagePermit
        let detail = try await local.run {
            try permit.check()
            return try engine.groupRead(request, as: GroupResponse.MessageDetail.self)
        }
        guard !Task.isCancelled, engine === catalogue, message(target) != nil,
              target.accepts(detail, for: action) else { throw PairedFailure.refused }
        return detail
    }

    func react(_ emoji: ConversationReactions.Emoji, to target: GroupResponse.MessageTarget) async throws {
        // A read-only member can still react if the group permits it.
        guard !busy, !Task.isCancelled, let live = message(target), let engine = catalogue,
              let room = room(target.room), room.phase == .connected else { throw PairedFailure.refused }
        let request = try target.reaction(emoji, live: live)
        try await writeMessage(request, engine: engine, room: room)
    }

    func changeMessage(_ target: GroupResponse.MessageTarget,
                       action: GroupResponse.MessageTarget.Action, text: String? = nil) async throws {
        guard !busy, !Task.isCancelled, action != .versions, action != .reveal,
              let live = message(target), let engine = catalogue, let room = room(target.room),
              action != .edit || room.writable,
              action != .moderate || room.mayModerateMessages,
              action != .deleteEveryone || !room.departing else { throw PairedFailure.refused }
        let request = try target.command(action, live: live, text: text)
        try await writeMessage(request, engine: engine, room: room)
    }

    private func writeMessage(_ request: GroupCommand, engine: PairedEngine, room: GroupResponse.Room,
                              reportPermit: ProfilePermit? = nil) async throws {
        let permit = messagePermit
        let revision = generation
        busy = true
        defer { if generation == revision { busy = false } }
        do {
            try await local.run {
                let result = try engine.groupWrite(request) {
                    try permit.check()
                    try reportPermit?.check()
                }
                guard result == 0 else { throw PairedFailure.uncertain }
            }
        } catch {
            try? await update(engine)
            throw error
        }
        // A subsequent snapshot failure cannot undo the committed change.
        guard engine === catalogue, foreground else { return }
        let localOnly = ["group_archive_report", "group_support_read", "group_support_delete"]
        if !localOnly.contains(request.op), room.needsNetwork || request.op == "group_revoke_invite" {
            flush(.group(room.id))
        }
        do { try await update(engine) }
        catch { if catalogue === engine { failed = true } }
    }

    func markVisible(_ target: GroupResponse.ReadTarget) async {
        guard !Task.isCancelled, foreground, let engine = catalogue,
              target.matches(account: owner, room: selected, session: selectionTicket, rows: history),
              let current = room(target.room), current.unread > 0 else { return }
        do {
            _ = try await local.run {
                try engine.groupWrite(GroupCommand(op: "group_mark_read", id: target.room, through: target.through))
            }
        } catch {
            // A removed row is not a reason to mark a newer one. Refresh
            // the list below and wait until the UI reports another edge.
        }
        if foreground && engine === catalogue { try? await update(engine) }
    }

    private func update(_ engine: PairedEngine) async throws {
        guard foreground, engine === catalogue else { throw PairedFailure.closed }
        let response = try await local.run {
            try engine.groupRead(GroupCommand(op: "group_list"), as: GroupResponse.List.self)
        }
        guard engine === catalogue, foreground else { throw PairedFailure.closed }
        guard let owner else { throw PairedFailure.closed }
        try await present(response.groups, owner: owner)
        guard engine === catalogue, foreground else { throw PairedFailure.closed }
        failed = false
        startWorkers()
        await loadHistory(engine)
    }

    func create(_ input: String, ownerName: String, as account: UUID, classic: Bool = false) async throws -> String {
        guard owner == account, !busy, foreground else {
            throw PairedFailure.invalid
        }
        let id = GroupResponse.groupID()
        try await change(GroupCommand.create(id: id, title: input, as: ownerName, classic: classic), as: account)
        return id
    }

    func invites(from chat: PairedConversation) async -> [GroupResponse.Offer] {
        guard let owner, let engine = chat.groupContact(for: owner), foreground else { return [] }
        let offers = try? await local.run {
            try engine.groupRead(GroupCommand(op: "group_invitations"), as: GroupResponse.Offers.self)
        }
        guard self.owner == owner, engine === chat.groupContact(for: owner) else { return [] }
        return offers?.invitations ?? []
    }

    func decide(_ offer: GroupResponse.Offer, from chat: PairedConversation, identity: DirectIdentity,
                join: Bool, acceptingClassic: Bool, confirmedName: String?, as account: UUID) async throws {
        guard owner == account, !busy, foreground,
              let contact = chat.groupContact(for: account), contact.identity == identity else {
            throw PairedFailure.closed
        }
        if join {
            let request = try offer.join(as: confirmedName, acceptingClassic: acceptingClassic)
            try await change(request, as: account,
                             chat: chat, contact: contact)
        } else {
            guard offer.mayDecline else { throw PairedFailure.refused }
            busy = true
            let revision = generation
            defer { if revision == generation { busy = false } }
            _ = try await local.run { try contact.groupWrite(GroupCommand(op: "group_decline", token: offer.token)) }
            await chat.groupChanged(on: contact)
        }
    }

    func selectInvite(to id: String, role: GroupResponse.InviteRole, expiresAt: Int64?,
                      pending: GroupResponse.Member?, account: UUID) -> GroupInvitation.Selection? {
        guard !busy, foreground, let current = room(id) else { return nil }
        let selection = GroupInvitation.Selection(account: account, session: selectionTicket, room: id,
                                                  title: current.title, role: role, pending: pending,
                                                  expiresAt: expiresAt, classic: current.textOnly)
        guard (try? invitationCommand(selection)) != nil else { return nil }
        return selection
    }

    private func invitationCommand(_ selection: GroupInvitation.Selection) throws -> GroupCommand {
        guard !failed, foreground, !Task.isCancelled else { throw PairedFailure.closed }
        return try selection.command(owner: owner, ticket: selectionTicket, current: room(selection.room),
                                     members: selected == selection.room ? members : [])
    }

    func invite(_ chat: PairedConversation, identity: DirectIdentity,
                choice: GroupInvitation.Selection) async throws {
        let command = try invitationCommand(choice)
        guard let contact = chat.groupContact(for: choice.account),
              contact.identity == identity else { throw PairedFailure.refused }
        try await change(command, as: choice.account, chat: chat, contact: contact, invitation: choice)
    }

    func revocation(for member: GroupResponse.Member, in id: String, account: UUID) -> GroupInvitation.Revocation? {
        guard foreground, !failed, !busy, owner == account, selected == id, room(id)?.departing == false,
              member.revocable, members.contains(member) else { return nil }
        return .init(account: account, session: selectionTicket, room: id, member: member)
    }

    func revoke(_ selection: GroupInvitation.Revocation) async throws {
        guard !Task.isCancelled, foreground, !failed, !busy, let current = room(selection.room),
              !current.departing, let engine = catalogue else { throw PairedFailure.closed }
        let command = try selection.command(owner: owner, ticket: selectionTicket, selected: selected, members: members)
        try await writeMessage(command, engine: engine, room: current)
    }

    struct ForwardRoom: Identifiable, Equatable {
        let id: String
        let title: String
        let owner: UUID
        let session: UUID
    }

    func forwardRoom(_ id: String, owner account: UUID) -> ForwardRoom? {
        guard account == owner, foreground, !failed, let privacy, privacy.owner == account,
              !privacy.hidden.contains(id), privacy.locks[id] == nil,
              let room = room(id), !room.textOnly, room.writable else { return nil }
        return ForwardRoom(id: id, title: room.title, owner: account, session: privacy.session)
    }

    func forwardSource(_ target: GroupResponse.MessageTarget) -> GroupResponse.Row? {
        guard room(target.room)?.textOnly == false, let privacy,
              !privacy.hidden.contains(target.room), privacy.locks[target.room] == nil,
              target.row.forwardable, let row = message(target), row.forwardable else { return nil }
        return row
    }

    enum Forward {
        case between(GroupResponse.MessageTarget, ForwardRoom)
        case toContact(GroupResponse.MessageTarget, PairedConversation, ConversationBookmark)
        case fromContact(PairedConversation, ConversationBookmark, ConversationExport, ForwardRoom)
    }

    /// Reserve both foreground sessions before writing on the catalogue lane.
    /// A successful write is already durable, even while Tor reconnects.
    func forward(_ copy: Forward, profile: XauProfile) async throws {
        guard !Task.isCancelled, !busy, foreground, !failed, let account = profile.slotID,
              owner == account, let name = profile.name, let engine = catalogue else { throw PairedFailure.closed }
        let command: GroupCommand
        let contact: PairedConversation?
        let handle: PairedEngine?
        let target: ForwardRoom?
        let sourcePermit: ProfilePermit?
        let permit = PairedConversation.ForwardPermit()
        switch copy {
        case let .between(source, room):
            guard let row = forwardSource(source), forwardRoom(room.id, owner: account) == room
            else { throw PairedFailure.refused }
            command = try source.forward(live: row, toGroup: room.id, as: name)
            contact = nil
            handle = nil
            sourcePermit = messagePermit
            target = room
        case let .toContact(source, chat, session):
            guard let row = forwardSource(source) else { throw PairedFailure.refused }
            command = try source.forward(live: row)
            contact = chat
            handle = try chat.reserveGroupForward(owner: account, session: session, permit: permit)
            sourcePermit = messagePermit
            target = nil
        case let .fromContact(chat, session, source, room):
            guard let original = chat.forwardCandidate(owner: account),
                  let item = source.resolveForward(in: original.rows), item.file == nil,
                  forwardRoom(room.id, owner: account) == room, let author = GroupResponse.cleanName(name)
            else { throw PairedFailure.refused }
            command = GroupCommand(op: "group_forward_from_contact", id: room.id, name: author,
                                   expected: item.expected, row: item.id.bytes.base64EncodedString(),
                                   direction: item.id.outgoing ? "sent" : "received")
            contact = chat
            handle = try chat.reserveGroupForward(owner: account, session: session, permit: permit)
            sourcePermit = nil
            target = room
        }
        busy = true
        forwardingPermit = permit
        defer {
            contact?.releaseGroupForward(permit)
            if forwardingPermit === permit { forwardingPermit = nil; busy = false }
        }
        try await withTaskCancellationHandler(operation: {
            try await local.run {
                try permit.check()
                try sourcePermit?.check()
                guard try engine.groupWrite(command, with: handle) == 0 else { throw PairedFailure.uncertain }
            }
        }, onCancel: { permit.revoke() })
        if let target {
            guard catalogue === engine, foreground else { return }
            flush(.group(target.id))
            do { try await update(engine) }
            catch { if catalogue === engine { failed = true } }
        } else if let contact, let handle {
            await contact.groupChanged(on: handle)
        }
    }

    func acceptsCodeText(_ request: XauGroupCodeText) -> Bool {
        guard foreground, !failed, request.owner == owner, request.destination == selected,
              request.ticket == selectionTicket, let current = room(request.destination), !current.textOnly
        else { return false }
        if let row = request.source {
            return request.matches(row, text: history.first { $0.id == row }?.codeText)
        }
        return current.writable
    }

    func sendCodeText(_ envelope: XauCodeEnvelope, to request: XauGroupCodeText,
                      profile: XauProfile, permit: ProfilePermit) async throws {
        guard request.source == nil, acceptsCodeText(request), profile.slotID == request.owner,
              let name = profile.name, !Task.isCancelled else { throw PairedFailure.closed }
        try permit.check()
        let wire = try envelope.wireText()
        guard wire.utf8.count <= 12_000 else { throw XauCodeError.tooLarge }
        try await change(GroupCommand(op: "group_post", id: request.destination, name: name, text: wire),
                         as: request.owner, code: (request, permit))
    }

    func acceptsFiles(_ route: GroupPrivacy.Route, session: UUID) -> Bool {
        foreground && !failed && filesEnabled && selectionTicket == session && selected == route.room &&
        authorized(route) && room(route.room)?.phase.canReadFiles == true
    }

    func upload(_ file: XauPickedAttachment, caption: String, to route: GroupPrivacy.Route,
                session: UUID, profile: XauProfile) async throws {
        guard !busy, profile.slotID == route.owner, let name = profile.name, let engine = catalogue,
              acceptsFiles(route, session: session), room(route.room)?.textOnly == false,
              room(route.room)?.writable == true else {
            throw PairedFailure.closed
        }
        guard connected else { throw PairedFailure.network }
        busy = true
        defer { if catalogue === engine { busy = false } }
        let queue = XauCatalogueQueue.group(route.room)
        let permit = messagePermit
        do {
            try await files.send(file, caption: caption, to: queue, as: name, engine: engine) { try permit.check() }
        } catch {
            if catalogue === engine, (error as? PairedFailure) == .uncertain { failed = true }
            throw error
        }
        // The local outbox has committed. A delayed or failed refresh must
        // never cause an item in the batch to be submitted a second time.
        guard catalogue === engine, foreground else { return }
        flush(queue)
        do { try await update(engine) }
        catch { if catalogue === engine { failed = true } }
    }

    func download(_ target: GroupResponse.MessageTarget) async throws -> Data {
        guard !busy, filesEnabled, let engine = catalogue, let row = message(target),
              room(target.room)?.phase.canReadFiles == true, row.file?.available == true else {
            throw PairedFailure.refused
        }
        let permit = messagePermit
        let data = try await files.receive(row, in: .group(target.room), engine: engine) { try permit.check() }
        guard catalogue === engine, room(target.room)?.phase.canReadFiles == true,
              message(target)?.file?.available == true else { throw PairedFailure.closed }
        return data
    }

    func post(_ text: String, to id: String, profile: XauProfile,
              replyingTo reply: GroupResponse.MessageTarget? = nil) async throws {
        guard let account = profile.slotID, let name = profile.name, selected == id, room(id)?.writable == true,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw PairedFailure.invalid }
        if let reply {
            guard room(id)?.textOnly == false, reply.room == id, reply.account == account,
                  let live = message(reply) else { throw PairedFailure.refused }
            try await change(reply.reply(text, as: name, live: live), as: account, replyingTo: reply)
        } else {
            try await change(GroupCommand(op: "group_post", id: id, name: name, text: text), as: account)
        }
    }

    private func change(_ request: GroupCommand, as account: UUID, chat: PairedConversation? = nil,
                        contact: PairedEngine? = nil, confirmation: GroupResponse.MemberChange? = nil,
                        invitation: GroupInvitation.Selection? = nil,
                        policySelection: GroupResponse.PolicySelection? = nil,
                        replyingTo reply: GroupResponse.MessageTarget? = nil,
                        code: (target: XauGroupCodeText, permit: ProfilePermit)? = nil) async throws {
        guard owner == account, !busy, foreground else { throw PairedFailure.closed }
        busy = true
        let revision = generation
        defer { if revision == generation { busy = false } }
        try await open(create: true)
        guard revision == generation, let engine = catalogue, foreground else { throw PairedFailure.closed }
        if let confirmation, !accepts(confirmation) { throw PairedFailure.refused }
        if let invitation { _ = try invitationCommand(invitation) }
        if let policySelection {
            guard !failed, policy == policySelection, policySelection.session == selectionTicket,
                  policySelection.room == selected, owner == account else { throw PairedFailure.refused }
        }
        if let chat, chat.groupContact(for: account) !== contact { throw PairedFailure.refused }
        if contact != nil && !connected { throw PairedFailure.network }
        if let reply {
            guard !Task.isCancelled, room(reply.room)?.writable == true,
                  message(reply)?.replyable == true else { throw PairedFailure.refused }
        }
        if let code {
            guard !Task.isCancelled, acceptsCodeText(code.target) else { throw PairedFailure.closed }
        }
        let permit = reply == nil && code == nil && invitation == nil ? nil : messagePermit
        let codePermit = code?.permit
        do {
            _ = try await local.run {
                try permit?.check()
                try codePermit?.check()
                return try engine.groupWrite(request, with: contact)
            }
        } catch {
            try? await update(engine)
            throw error
        }
        guard engine === catalogue, foreground else { return }
        if let chat, let contact { await chat.groupChanged(on: contact) }
        if let id = request.id, request.op == "group_post" || request.op == "group_invite" ||
            confirmation != nil || policySelection != nil {
            flush(.group(id))
        }
        // A read failure after a committed post cannot make the UI resend it.
        do { try await update(engine) }
        catch { if engine === catalogue { failed = true } }
    }

    private func stopWorkers() {
        batchWorker?.cancel()
        batchWorker = nil
        for task in readers.values { task.cancel() }
        for task in senders.values { task.cancel() }
        readers.removeAll()
        senders.removeAll()
        requested.removeAll()
    }

    private func startWorkers() {
        guard connected, foreground, let engine = catalogue else { return }
        startBatchWorker()
        var active = Set(catalogueRooms.filter(\.receivesMessages).map { XauCatalogueQueue.group($0.id) })
        var draining = Set(catalogueRooms.filter(\.needsCleanup).map { XauCatalogueQueue.group($0.id) })
        active.formUnion(vaults.rooms.filter(\.receiving).map { .vault($0.id) })
        draining.formUnion(vaults.rooms.filter(\.draining).map { .vault($0.id) })
        for id in Array(readers.keys) where !active.contains(id) {
            readers.removeValue(forKey: id)?.cancel()
        }
        for id in Array(senders.keys) where !active.contains(id) && !draining.contains(id) {
            senders.removeValue(forKey: id)?.cancel()
            requested.remove(id)
        }
        for id in draining { flush(id) }
        for id in active where readers[id] == nil {
            flush(id)
            let lane = PairedLane("group.incoming")
            readers[id] = Task { [weak self] in
                var delay: UInt64 = 1
                while !Task.isCancelled {
                    do {
                        _ = try await lane.run { try engine.groupWrite(id.poll) }
                        guard let self, !Task.isCancelled, self.catalogue === engine else { return }
                        self.flush(id)
                        try await self.update(engine, queue: id)
                        delay = 1
                        try? await Task.sleep(nanoseconds: 120_000_000)
                    } catch {
                        if Task.isCancelled { return }
                        try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                        delay = min(20, delay * 2)
                    }
                }
            }
        }
    }

    private func update(_ engine: PairedEngine, queue: XauCatalogueQueue) async throws {
        switch queue {
        case .group: try await update(engine)
        case .vault: try await vaults.reload(engine)
        }
    }

    private func flush(_ id: XauCatalogueQueue) {
        guard let engine = catalogue, connected, foreground else { return }
        requested.insert(id)
        guard senders[id] == nil else { return }
        let lane = outgoing
        senders[id] = Task { [weak self] in
            var delay: UInt64 = 1
            var refreshNeeded = false
            while let self, !Task.isCancelled, self.catalogue === engine, self.requested.remove(id) != nil {
                do {
                    if refreshNeeded {
                        // The last flush may have already finished cleanup.
                        // Retry its failed catalogue read before asking for more.
                        try await self.update(engine, queue: id)
                        refreshNeeded = false
                        guard !Task.isCancelled, self.catalogue === engine else { return }
                    }
                    let sent = try await lane.run { try engine.groupWrite(id.flush) }
                    guard !Task.isCancelled, self.catalogue === engine else { return }
                    if sent == 1 {
                        self.requested.insert(id)
                        refreshNeeded = true
                        try await self.update(engine, queue: id)
                        refreshNeeded = false
                    }
                    delay = 1
                } catch {
                    if Task.isCancelled { return }
                    self.requested.insert(id)
                    try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                    delay = min(20, delay * 2)
                }
            }
            if !Task.isCancelled { self?.senders[id] = nil }
        }
    }
}

extension XauGroups {
    var supportScope: GroupResponse.ReportScope? {
        guard let supportUnread, (0...256).contains(supportUnread) else { return nil }
        return reportScope
    }

    private func readSupport<Value: Decodable & Sendable>(_ type: Value.Type, scope: GroupResponse.ReportScope,
                                                         member: String?, permit: ProfilePermit) async throws -> Value {
        guard !Task.isCancelled, supportScope == scope, let engine = catalogue else { throw PairedFailure.closed }
        let selectedPermit = messagePermit
        let result = try await local.run {
            try selectedPermit.check()
            try permit.check()
            let request = GroupCommand(op: "group_support", id: scope.room, member: member)
            return try engine.groupRead(request, as: type)
        }
        try permit.check()
        guard !Task.isCancelled, engine === catalogue, supportScope == scope else { throw PairedFailure.closed }
        return result
    }

    func supportTopics(in scope: GroupResponse.ReportScope, permit: ProfilePermit) async throws -> [GroupResponse.SupportTopic] {
        let result = try await readSupport(GroupResponse.SupportTopics.self, scope: scope, member: nil, permit: permit)
        return try result.validated(for: scope, members: members)
    }

    func supportChat(_ topic: GroupResponse.SupportTopic, in scope: GroupResponse.ReportScope,
                     permit: ProfilePermit) async throws -> GroupResponse.SupportChat {
        let result = try await readSupport(GroupResponse.SupportChat.self, scope: scope, member: topic.member, permit: permit)
        guard topic.matches(scope, members: members) else { throw PairedFailure.closed }
        return try result.validated()
    }

    func sendSupport(_ text: String, to audience: GroupResponse.SupportAudience,
                     topic: GroupResponse.SupportTopic, chat: GroupResponse.SupportChat, permit: ProfilePermit) async throws {
        guard !busy, !Task.isCancelled, let scope = supportScope, audience.scope == scope,
              let engine = catalogue, let room = room(scope.room) else { throw PairedFailure.refused }
        let command = try audience.command(text, current: chat.audience(scope, topic: topic, members: members))
        try await writeMessage(command, engine: engine, room: room, reportPermit: permit)
    }

    func updateSupport(_ topic: GroupResponse.SupportTopic, in scope: GroupResponse.ReportScope,
                       delete: Bool, permit: ProfilePermit) async throws {
        guard !busy, !Task.isCancelled, supportScope == scope, topic.matches(scope, members: members),
              let engine = catalogue, let room = room(scope.room) else { throw PairedFailure.refused }
        let command = try topic.action(in: scope, delete: delete)
        try await writeMessage(command, engine: engine, room: room, reportPermit: permit)
    }
}

extension XauGroups {
    var reportScope: GroupResponse.ReportScope? {
        guard foreground, !failed, let owner, let destination, authorized(destination),
              let selected, destination.room == selected, let current = room(selected), !current.textOnly
        else { return nil }
        return .init(account: owner, room: current, session: selectionTicket, members: members)
    }

    func reportDestination(_ target: GroupResponse.MessageTarget) -> GroupResponse.ReportDestination? {
        guard let live = message(target) else { return nil }
        return reportScope?.destination(for: target, live: live, members: members)
    }

    func sendReport(_ draft: GroupResponse.ReportDraft, comment: String, permit: ProfilePermit) async throws {
        guard !busy, !Task.isCancelled, let engine = catalogue, let room = room(draft.scope.room),
              reportDestination(draft.target) == .moderators, let live = message(draft.target)
        else { throw PairedFailure.refused }
        let request = try draft.command(comment: comment, current: reportScope, live: live)
        try await writeMessage(request, engine: engine, room: room, reportPermit: permit)
    }

    // Keep reports out of the catalogue, normal rows and unread previews.
    // Only the active report sheet can request and retain this projection.
    func reports(in scope: GroupResponse.ReportScope, permit: ProfilePermit) async throws -> [GroupResponse.Report] {
        guard reportScope == scope, let engine = catalogue else { throw PairedFailure.refused }
        let selectedPermit = messagePermit
        let list = try await local.run {
            try selectedPermit.check()
            try permit.check()
            let request = GroupCommand(op: "group_reports", id: scope.room)
            return try engine.groupRead(request, as: GroupResponse.ReportList.self).validated(for: scope)
        }
        try permit.check()
        guard !Task.isCancelled, engine === catalogue, reportScope == scope else { throw PairedFailure.closed }
        return list
    }

    func archiveReport(_ report: GroupResponse.Report, in scope: GroupResponse.ReportScope,
                       permit: ProfilePermit) async throws {
        guard !busy, !Task.isCancelled, reportScope == scope, let engine = catalogue,
              let room = room(scope.room) else { throw PairedFailure.refused }
        try await writeMessage(report.archive(in: scope), engine: engine, room: room, reportPermit: permit)
    }

    func moderateReport(_ report: GroupResponse.Report, in scope: GroupResponse.ReportScope,
                        target: GroupResponse.MessageTarget, permit: ProfilePermit) async throws {
        guard !busy, !Task.isCancelled, reportScope == scope, let engine = catalogue,
              let room = room(scope.room), room.mayModerateMessages, let live = message(target),
              let current = report.moderation(in: history, scope: scope), current.id == target.id
        else { throw PairedFailure.refused }
        try await writeMessage(target.command(.moderate, live: live), engine: engine, room: room, reportPermit: permit)
    }
}

extension XauGroups {
    struct Recipient: Identifiable, Equatable {
        let id: UUID
        let number: Int
        let identity: DirectIdentity
        let name: String
    }

    func recipients(for account: UUID) -> [Recipient] {
        guard owner == account, foreground, let directory else { return [] }
        return directory.sessions.compactMap { chat in
            guard let contact = chat.groupContact(for: account), let view = chat.snapshot else { return nil }
            return Recipient(id: chat.subscriptionID, number: chat.localNumber,
                             identity: contact.identity, name: view.contactName)
        }
    }

    private func resolve(_ recipient: Recipient, for account: UUID) -> (PairedConversation, PairedEngine)? {
        guard owner == account, foreground, let directory,
              let chat = directory.sessions.first(where: { $0.subscriptionID == recipient.id }),
              chat.localNumber == recipient.number, let name = chat.snapshot?.contactName,
              name.utf8.elementsEqual(recipient.name.utf8),
              let contact = chat.groupContact(for: account), contact.identity == recipient.identity
        else { return nil }
        return (chat, contact)
    }

    func invitePlan(_ id: String, for recipients: [Recipient], account: UUID) async throws -> GroupInvitePlan {
        guard owner == account, let catalogue, !failed, room(id)?.departing == false, foreground,
              !Task.isCancelled, Set(recipients.map(\.identity)).count == recipients.count else {
            throw PairedFailure.closed
        }
        let contacts = try recipients.map { person -> PairedEngine in
            guard let (_, contact) = resolve(person, for: account) else { throw PairedFailure.refused }
            return contact
        }
        let plan = try await local.run { try catalogue.groupInvitePlan(id, contacts: contacts) }
        guard !Task.isCancelled, catalogue === self.catalogue, foreground, owner == account,
              room(id)?.departing == false else { throw PairedFailure.closed }
        // A plan read can expire the last unreserved invitation even while
        // offline. Ask the engine for the current room, preserving any
        // reservation that still needs a retry on another contact.
        if room(id)?.hasBatch == true, plan.queuedCount == 0, !plan.states.contains(.retry) {
            try await update(catalogue)
            guard !Task.isCancelled, catalogue === self.catalogue, foreground, owner == account,
                  room(id)?.departing == false else { throw PairedFailure.closed }
        }
        return plan
    }

    func inviteMany(_ people: [Recipient], selection: GroupInvitation.Selection) async throws {
        _ = try invitationCommand(selection)
        let plan = try await invitePlan(selection.room, for: people, account: selection.account)
        _ = try invitationCommand(selection)
        guard !busy, let engine = catalogue else { throw PairedFailure.closed }
        let command = try plan.authorize(selection, indexes: Array(people.indices))
        let contacts = try people.map { person -> PairedEngine in
            guard let (_, contact) = resolve(person, for: selection.account) else { throw PairedFailure.refused }
            return contact
        }
        let permit = messagePermit
        let privacy = privacyPermit
        busy = true
        defer { if catalogue === engine { busy = false } }
        do {
            try await local.run {
                try permit.check()
                try privacy.check()
                try engine.groupInviteBatch(command, contacts: contacts)
            }
        } catch {
            if catalogue === engine { try? await update(engine) }
            throw error
        }
        if catalogue === engine { try await update(engine) }
    }

    func cancelBatch(_ id: String, batch: String, person: Recipient?, account: UUID) async throws {
        guard !busy, !failed, !Task.isCancelled, !batch.isEmpty, foreground,
              owner == account, room(id)?.hasBatch == true, let engine = catalogue else {
            throw PairedFailure.closed
        }
        let contact = person.flatMap { resolve($0, for: account)?.1 }
        guard person == nil || contact != nil else { throw PairedFailure.refused }
        let command = GroupCommand(op: person == nil ? "group_cancel_batch" : "group_cancel_invite",
                                   id: id, batch: batch)
        let permit = messagePermit
        let privacy = privacyPermit
        busy = true
        defer { if catalogue === engine { busy = false } }
        try await local.run {
            try permit.check()
            try privacy.check()
            _ = try engine.groupWrite(command, with: contact)
        }
        if catalogue === engine { try await update(engine) }
    }

    // Queue authority lives in the encrypted group. Resolve every recipient
    // again after unlock and after a network change. Do not retain a handle
    // while waiting for the previous guest to finish joining.
    private func startBatchWorker() {
        guard batchWorker == nil, directory != nil, connected, foreground, catalogue != nil,
              catalogueRooms.contains(where: \.hasBatch) else { return }
        batchWorker = Task { [weak self] in
            while !Task.isCancelled, let rooms = self?.catalogueRooms.filter(\.hasBatch), !rooms.isEmpty {
                for room in rooms where !Task.isCancelled {
                    await self?.dispatchNext(in: room.id)
                }
                do { try await Task.sleep(nanoseconds: 4_000_000_000) } catch { return }
            }
            if !Task.isCancelled { self?.batchWorker = nil }
        }
    }

    private func dispatchNext(in id: String) async {
        guard let owner, let engine = catalogue, !busy, connected, !failed, foreground,
              room(id)?.hasBatch == true else { return }
        let people = recipients(for: owner)
        guard let plan = try? await invitePlan(id, for: people, account: owner) else { return }
        var offers: [GroupResponse.Member] = []
        if plan.states.contains(.retry) {
            guard let snapshot = try? await local.run({
                try engine.groupRead(GroupCommand(op: "group_snapshot", id: id), as: GroupResponse.History.self)
            }), snapshot.id == id else { return }
            offers = snapshot.members ?? []
        }
        for index in people.indices {
            guard engine === catalogue, connected, !busy, !failed, !Task.isCancelled,
                  let current = room(id), current.hasBatch else { return }
            let reserved = offers.first { $0.id == plan.members[index] }
            guard let request = plan.dispatch(room: current, index: index, reserved: reserved),
                  let (chat, contact) = resolve(people[index], for: owner) else { continue }
            do {
                try await change(request, as: owner, chat: chat, contact: contact)
                return
            } catch {
                // Only try another authorization when the first contact is
                // known to be unavailable. A write may already be durable.
                if (error as? PairedFailure) != .refused { return }
            }
        }
    }
}
