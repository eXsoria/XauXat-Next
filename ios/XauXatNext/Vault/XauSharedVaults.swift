import Combine
import Foundation
import UIKit

/// This object never creates a transport. XauGroups owns the catalogue
/// handle, the Tor subscription, and a single reader per typed queue.
@MainActor
final class XauSharedVaults: ObservableObject {
    @Published private(set) var rooms: [SharedVault.Room] = []
    @Published private(set) var rows: [GroupResponse.Row] = []
    @Published private(set) var members: [GroupResponse.Member] = []
    @Published private(set) var departure: GroupResponse.Departure?
    @Published private(set) var failed = false
    @Published private(set) var busy = false
    @Published private(set) var ready = false
    private weak var groups: XauGroups?
    private let local = PairedLane("vault.local")
    private var revision = UUID()
    private var reading = UUID()
    private var selected: XauVaultGate?

    init(groups: XauGroups) { self.groups = groups }

    func lock() {
        revision = UUID()
        reading = UUID()
        close()
        rooms = []
        failed = false
        busy = false
    }

    func current(_ owner: UUID) -> Bool {
        PersonalVault.Plan.current == .plus && groups?.owner == owner &&
        UIApplication.shared.applicationState == .active && UIApplication.shared.isProtectedDataAvailable
    }

    func room(_ id: String) -> SharedVault.Room? { rooms.first { $0.id == id } }

    func reload(_ engine: PairedEngine) async throws {
        guard let groups, groups.ownsVaultEngine(engine) else { throw PairedFailure.closed }
        let token = UUID()
        reading = token
        do {
            let list = try await local.run {
                try engine.groupRead(GroupCommand(op: "vault_list"), as: SharedVault.List.self)
            }
            guard token == reading, groups.ownsVaultEngine(engine) else { return }
            guard Set(list.groups.map(\.id)).count == list.groups.count else { throw PairedFailure.invalid }
            if rooms != list.groups {
                rooms = list.groups
                groups.vaultsChanged(engine)
            }
            if let gate = selected {
                guard gate.current(gate.request) else { close(); return }
                let scope = gate.scope, id = gate.room
                let snapshot = try await local.run {
                    try scope.check()
                    return try engine.groupRead(GroupCommand(op: "vault_snapshot", id: id), as: GroupResponse.History.self)
                }
                guard token == reading, groups.ownsVaultEngine(engine), selected === gate,
                      gate.current(gate.request) else { return }
                guard snapshot.id == id else { throw PairedFailure.invalid }
                if rows != snapshot.rows { rows = snapshot.rows }
                let roster = snapshot.members ?? []
                if members != roster { members = roster }
                let next = snapshot.departure(account: scope.owner, session: gate.id)
                if departure != next { departure = next }
                if !ready { ready = true }
            }
            if failed { failed = false }
        } catch {
            if token == reading, groups.ownsVaultEngine(engine) { failed = true }
            throw error
        }
    }

    func challenge(_ room: String, profile: XauProfile) async throws -> XauVaultGate {
        guard let owner = profile.slotID, current(owner), self.room(room) != nil,
              selected == nil, !busy else { throw PairedFailure.closed }
        let scope = try PersonalVault.Scope(owner: owner, account: profile.vaultPermit(for: owner))
        let key = ConversationLock.Scope(owner: owner, sharedVault: room)
        let version = revision
        let stamp = try await ConversationLockStore.shared.stamp(for: key)
        try scope.check()
        guard version == revision, current(owner), profile.slotID == owner, self.room(room) != nil,
              selected == nil else { throw PairedFailure.closed }
        let request = ConversationLock.Request(id: UUID(), scope: key, session: version, expected: stamp,
                                               action: stamp == nil ? .setup : .open(UUID()))
        return XauVaultGate(vaults: self, profile: profile, scope: scope, room: room, request: request)
    }

    fileprivate func accepts(_ gate: XauVaultGate) -> Bool {
        current(gate.scope.owner) && revision == gate.request.session && room(gate.room) != nil &&
        (selected === gate || (!gate.granted && selected == nil))
    }

    fileprivate func enter(_ gate: XauVaultGate) throws {
        guard selected == nil, gate.current(gate.request) else { throw PairedFailure.closed }
        selected = gate
        ready = false
    }

    func refresh(_ gate: XauVaultGate) async {
        guard selected === gate, gate.current(gate.request), let groups else { return }
        do {
            guard let engine = try await groups.sharedVaultEngine(owner: gate.scope.owner, create: false),
                  selected === gate, gate.current(gate.request) else { return }
            try await reload(engine)
        } catch {
            if selected === gate { failed = true }
        }
    }

    func close(_ gate: XauVaultGate? = nil) {
        gate?.scope.view.revoke()
        if let gate, selected !== gate { return }
        if let selected { groups?.files.cancel(.vault(selected.room)) }
        selected?.scope.view.revoke()
        selected = nil
        ready = false
        rows = []
        members = []
        departure = nil
    }

    func invitations(_ chat: PairedConversation, owner: UUID) async throws -> [GroupResponse.Offer] {
        guard current(owner), let contact = chat.groupContact(for: owner) else { return [] }
        let offers = try await local.run {
            try contact.groupRead(GroupCommand(op: "vault_invitations"), as: GroupResponse.Offers.self)
        }
        guard current(owner), !Task.isCancelled, chat.groupContact(for: owner) === contact else { return [] }
        return offers.invitations
    }

    func create(_ title: String, name: String, profile: XauProfile, scope: PersonalVault.Scope) async throws -> String {
        let id = GroupResponse.groupID()
        let command = try SharedVault.create(id: id, title: title, name: name)
        try await write(command, scope: scope) {
            profile.slotID == scope.owner && profile.name.flatMap(GroupResponse.cleanName) == name
        }
        return id
    }

    func decide(_ offer: GroupResponse.Offer, from chat: PairedConversation, identity: DirectIdentity,
                joining: Bool, name: String?, profile: XauProfile, scope: PersonalVault.Scope) async throws {
        let command = try SharedVault.decide(offer, joining: joining, name: name)
        guard let contact = chat.groupContact(for: scope.owner), contact.identity == identity else {
            throw PairedFailure.closed
        }
        try await write(command, scope: scope, chat: chat, contact: contact) {
            profile.slotID == scope.owner && (!joining || profile.name.flatMap(GroupResponse.cleanName) == name)
        }
    }

    func invite(_ chat: PairedConversation, identity: DirectIdentity, retry: Bool, gate: XauVaultGate) async throws {
        guard let contact = chat.groupContact(for: gate.scope.owner), contact.identity == identity else {
            throw PairedFailure.closed
        }
        let command = GroupCommand(op: "vault_invite", id: gate.room, role: "member")
        try await write(command, scope: gate.scope, gate: gate, chat: chat, contact: contact) {
            guard let room = self.room(gate.room) else { return false }
            return retry ? room.mayResume(self.members) : room.mayInvite
        }
    }

    func remove(_ choice: GroupResponse.MemberChange, gate: XauVaultGate) async throws {
        guard choice.action == .remove else { throw PairedFailure.invalid }
        let command = GroupCommand(op: "vault_remove", id: gate.room, expected: choice.token, member: choice.member.id)
        try await write(command, scope: gate.scope, gate: gate) {
            self.room(gate.room)?.role == "owner" &&
            choice.matches(account: gate.scope.owner, room: gate.room, session: gate.id, members: self.members)
        }
    }

    func leave(_ choice: GroupResponse.Departure, gate: XauVaultGate) async throws {
        let command = GroupCommand(op: "vault_leave", id: gate.room, action: choice.action.rawValue, expected: choice.expected)
        try await write(command, scope: gate.scope, gate: gate) {
            self.departure == choice && choice.room == gate.room && choice.session == gate.id
        }
    }

    func post(_ text: String, profile: XauProfile, gate: XauVaultGate) async throws {
        guard let name = profile.name.flatMap(GroupResponse.cleanName), SharedVault.valid(text) else {
            throw PairedFailure.invalid
        }
        let command = GroupCommand(op: "vault_post", id: gate.room, name: name, text: text)
        try await write(command, scope: gate.scope, gate: gate) {
            self.room(gate.room)?.writable == true && profile.name.flatMap(GroupResponse.cleanName) == name
        }
    }

    private func acceptsFiles(_ gate: XauVaultGate) -> Bool {
        selected === gate && gate.granted && gate.current(gate.request) && ready && !failed &&
        groups?.filesEnabled == true && room(gate.room)?.phase.canReadFiles == true
    }

    func source(_ row: GroupResponse.Row, gate: XauVaultGate) -> SharedVault.FileSource? {
        guard acceptsFiles(gate), !busy else { return nil }
        let target = SharedVault.FileSource(account: gate.scope.owner, room: gate.room, session: gate.id, row: row)
        return fileRow(target, gate: gate) == nil ? nil : target
    }

    func fileRow(_ target: SharedVault.FileSource, gate: XauVaultGate) -> GroupResponse.Row? {
        guard acceptsFiles(gate) else { return nil }
        return target.resolve(account: gate.scope.owner, room: gate.room, session: gate.id, rows: rows)
    }

    func openFile(_ target: SharedVault.FileSource, gate: XauVaultGate) async throws -> Data {
        guard !busy, let groups, fileRow(target, gate: gate) != nil else { throw PairedFailure.closed }
        let version = revision, scope = gate.scope
        busy = true
        defer { if version == revision { busy = false } }
        guard let engine = try await groups.sharedVaultEngine(owner: scope.owner, create: false),
              let current = fileRow(target, gate: gate) else { throw PairedFailure.closed }
        let data = try await groups.files.receive(current, in: .vault(gate.room), engine: engine) {
            try scope.check()
        }
        try scope.check()
        guard groups.ownsVaultEngine(engine), fileRow(target, gate: gate) != nil else {
            throw PairedFailure.closed
        }
        return data
    }

    func sendFile(_ file: XauPickedAttachment, caption: String, gate: XauVaultGate,
                  profile: XauProfile) async throws {
        let scope = gate.scope
        guard !busy, acceptsFiles(gate), let groups, groups.filesEnabled,
              room(gate.room)?.writable == true, profile.slotID == scope.owner,
              let name = profile.name.flatMap(GroupResponse.cleanName) else { throw PairedFailure.closed }
        guard file.single == nil, !file.allowSave, caption.isEmpty || SharedVault.valid(caption)
        else { throw PairedFailure.invalid }
        let version = revision
        busy = true
        defer { if version == revision { busy = false } }
        guard let engine = try await groups.sharedVaultEngine(owner: scope.owner, create: false),
              acceptsFiles(gate), profile.name.flatMap(GroupResponse.cleanName) == name,
              room(gate.room)?.writable == true else { throw PairedFailure.closed }
        guard groups.connected else { throw PairedFailure.network }
        try scope.check()
        try await groups.files.send(file, caption: caption, to: .vault(gate.room), as: name, engine: engine) {
            try scope.check()
        }
        // A committed attachment must not be sent twice after a lost refresh.
        guard groups.ownsVaultEngine(engine) else { return }
        groups.vaultsChanged(engine, flush: gate.room)
        try? await reload(engine)
    }

    func markVisible(_ row: String, gate: XauVaultGate) async {
        guard !busy, ready, selected === gate, gate.current(gate.request), let groups,
              (room(gate.room)?.unreadCount ?? 0) > 0 else { return }
        do {
            guard let engine = try await groups.sharedVaultEngine(owner: gate.scope.owner, create: false),
                  selected === gate, gate.current(gate.request), rows.contains(where: { $0.id == row }) else { return }
            let scope = gate.scope
            let command = GroupCommand(op: "vault_mark_read", id: gate.room, through: row)
            _ = try await local.run { try scope.check(); return try engine.groupWrite(command) }
            try await reload(engine)
        } catch { /* Leave the unread edge in place on an interrupted read. */ }
    }

    private func write(_ command: GroupCommand, scope: PersonalVault.Scope, gate: XauVaultGate? = nil,
                       chat: PairedConversation? = nil, contact: PairedEngine? = nil,
                       validate: () -> Bool) async throws {
        let owner = scope.owner
        try scope.check()
        guard let groups, current(owner), !busy, validate() else { throw PairedFailure.closed }
        let version = revision
        busy = true
        defer { if version == revision { busy = false } }
        let declining = command.op == "vault_decline"
        let engine: PairedEngine
        if declining, let contact { engine = contact }
        else if let opened = try await groups.sharedVaultEngine(owner: owner, create: gate == nil) { engine = opened }
        else { throw PairedFailure.closed }
        try scope.check()
        guard version == revision, current(owner), validate() else { throw PairedFailure.closed }
        if let gate {
            guard selected === gate, gate.current(gate.request), ready, !failed else { throw PairedFailure.refused }
        }
        if let chat {
            guard let contact, contact === chat.groupContact(for: owner) else { throw PairedFailure.closed }
            if !declining && !groups.connected { throw PairedFailure.network }
        }
        do {
            try await local.run {
                try scope.check()
                guard try engine.groupWrite(command, with: declining ? nil : contact) == 0 else {
                    throw PairedFailure.uncertain
                }
            }
        } catch {
            if !declining { try? await reload(engine) }
            throw error
        }
        // A refresh failure cannot undo the durable write or justify retrying it.
        guard version == revision, current(owner) else { return }
        if let chat, let contact { await chat.groupChanged(on: contact) }
        guard !declining, groups.ownsVaultEngine(engine) else { return }
        groups.vaultsChanged(engine, flush: gate?.room)
        try? await reload(engine)
    }
}

@MainActor
final class XauVaultGate: XauLockAuthority, Identifiable {
    let id = UUID()
    let request: ConversationLock.Request
    let scope: PersonalVault.Scope
    let room: String
    @Published private(set) var granted = false
    private weak var vaults: XauSharedVaults?
    private weak var profile: XauProfile?

    fileprivate init(vaults: XauSharedVaults, profile: XauProfile, scope: PersonalVault.Scope, room: String,
                     request: ConversationLock.Request) {
        self.vaults = vaults
        self.profile = profile
        self.scope = scope
        self.room = room
        self.request = request
    }

    var lockUnavailable: Bool { !current(request) }
    func staysOpen(after request: ConversationLock.Request) -> Bool { granted }

    func current(_ request: ConversationLock.Request) -> Bool {
        request == self.request && profile?.slotID == scope.owner &&
        (try? scope.account.check()) != nil && (try? scope.view.check()) != nil && vaults?.accepts(self) == true
    }

    func applyLock(_ requested: ConversationLock.Request, with credential: ConversationLock.Credential) async throws {
        guard current(requested), let vaults, !granted else { throw ConversationLock.Issue.unavailable }
        let result = try await ConversationLockStore.shared.apply(requested, with: credential) { [weak self] in
            self?.current(requested) == true
        }
        guard result != nil, !Task.isCancelled, current(requested) else { throw ConversationLock.Issue.unavailable }
        try vaults.enter(self)
        granted = true
    }
}
