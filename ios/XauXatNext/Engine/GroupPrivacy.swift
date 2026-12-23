import Foundation
import Security
import Combine
import UIKit

/// This Keychain record contains only per-profile opaque identifiers. A PIN
/// replacement prepares a new verifier first, then switches the whole record
/// atomically. An interruption can never reset the old PIN or unhide a room.
struct GroupArchive: Codable, Equatable, Sendable {
    let revision: UUID
    let pin: UUID
    let entries: Set<String>

    var valid: Bool {
        entries.allSatisfy {
            $0.utf8.count == 44 && Data(base64Encoded: $0)?.count == 32
        }
    }

    func changing(_ key: String, hidden: Bool) throws -> Self {
        guard !key.isEmpty, entries.contains(key) != hidden else { throw PairedFailure.refused }
        var next = entries
        if hidden { next.insert(key) } else { next.remove(key) }
        return Self(revision: UUID(), pin: pin, entries: next)
    }
}

actor GroupArchiveStore {
    static let shared = GroupArchiveStore()
    private func query(_ owner: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrAccount as String: owner.uuidString,
         kSecAttrService as String: "pt.exsoria.xauxat.next.group-archive.v1",
         kSecAttrSynchronizable as String: false]
    }

    func read(_ owner: UUID) throws -> GroupArchive? {
        var request = query(owner)
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data,
              let value = try? JSONDecoder().decode(GroupArchive.self, from: bytes), value.valid
        else { throw ConversationLock.Issue.unavailable }
        return value
    }

    func replace(_ previous: GroupArchive?, with next: GroupArchive, owner: UUID,
                 permit: ProfilePermit) throws {
        guard next.valid, try read(owner) == previous else { throw ConversationLock.Issue.unavailable }
        let bytes = try JSONEncoder().encode(next)
        var item = query(owner)
        try permit.check()
        try Task.checkCancellation()
        let status: OSStatus
        if previous == nil {
            item[kSecValueData as String] = bytes
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(item as CFDictionary, nil)
        } else {
            status = SecItemUpdate(item as CFDictionary, [kSecValueData as String: bytes] as CFDictionary)
        }
        guard status == errSecSuccess else { throw ConversationLock.Issue.unavailable }
    }
}

/// The UI never receives an archived room from the ordinary catalogue, nor
/// a locked room's preview, even while a protected destination is visible.
struct GroupListing: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let preview: String
    let lastDate: Date?
    let unread: Int
    let locked: Bool
    var badge: Int { locked ? 0 : unread }

    init(_ room: GroupResponse.Room, locked: Bool) {
        id = room.id
        title = room.title
        self.locked = locked
        preview = locked ? "Conversa trancada" : room.preview
        lastDate = room.lastDate
        unread = room.unread
    }
}

struct GroupPrivacy: Sendable {
    let owner: UUID
    var session = UUID()
    var archive: GroupArchive?
    var archiveStamp: ConversationLock.Stamp?
    var keys: [String: String] = [:]
    var locks: [String: ConversationLock.Stamp] = [:]
    var hidden = Set<String>()

    struct Grant: Equatable, Sendable {
        let owner: UUID
        let session: UUID
        let revision: UUID

        fileprivate init(owner: UUID, session: UUID, revision: UUID) {
            self.owner = owner
            self.session = session
            self.revision = revision
        }
    }

    struct Route: Identifiable, Equatable, Sendable {
        let id = UUID()
        let room: String
        let owner: UUID
        let session: UUID
        let grant: Grant?
        let lock: ConversationLock.Stamp?
        var protected: Bool { grant != nil || lock != nil }

        fileprivate init(room: String, owner: UUID, session: UUID, grant: Grant?, lock: ConversationLock.Stamp?) {
            self.room = room
            self.owner = owner
            self.session = session
            self.grant = grant
            self.lock = lock
        }
    }

    func matches(_ grant: Grant) -> Bool {
        owner == grant.owner && session == grant.session && archive?.revision == grant.revision
    }

    func unlockedRoute(_ room: String, grant: Grant?) -> Route? {
        guard locks[room] == nil else { return nil }
        let route = Route(room: room, owner: owner, session: session, grant: grant, lock: nil)
        return accepts(route) ? route : nil
    }

    func accepts(_ route: Route) -> Bool {
        guard owner == route.owner, keys[route.room] != nil,
              locks[route.room] == route.lock else { return false }
        if route.protected && session != route.session { return false }
        if let grant = route.grant { return matches(grant) && hidden.contains(route.room) }
        return !hidden.contains(route.room)
    }

    func listings(_ rooms: [GroupResponse.Room], archived: Grant? = nil) -> [GroupListing] {
        if let archived, !matches(archived) { return [] }
        return rooms.compactMap {
            guard keys[$0.id] != nil, hidden.contains($0.id) == (archived != nil) else { return nil }
            return GroupListing($0, locked: locks[$0.id] != nil)
        }
    }

    mutating func updateArchive(_ value: GroupArchive?, stamp: ConversationLock.Stamp?) {
        archive = value
        archiveStamp = stamp
        hidden = Set(keys.compactMap { id, key in value?.entries.contains(key) == true ? id : nil })
    }

    static func restore(_ owner: UUID) async throws -> Self {
        let archive = try await GroupArchiveStore.shared.read(owner)
        var privacy = Self(owner: owner)
        if let archive {
            let scope = ConversationLock.Scope(owner: owner, archivePIN: archive.pin)
            guard let stamp = try await ConversationLockStore.shared.stamp(for: scope) else {
                throw ConversationLock.Issue.unavailable
            }
            privacy.updateArchive(archive, stamp: stamp)
        }
        return privacy
    }
}

extension ConversationLockStore {
    func groupLocks(for rooms: Set<String>, owner: UUID) throws -> [String: ConversationLock.Stamp] {
        var result: [String: ConversationLock.Stamp] = [:]
        for id in rooms {
            try Task.checkCancellation()
            result[id] = try stamp(for: .init(owner: owner, group: id))
        }
        return result
    }
}

/// One verified request is scoped to a room, or to this version of the
/// archive. Verifying a change cannot also reveal the other hidden rooms.
@MainActor
final class XauGroupChallenge: XauLockAuthority, Identifiable {
    enum Purpose {
        case lock(String)
        case open(String, GroupPrivacy.Grant?)
        case archive(String, hidden: Bool)
        case browse
        case configure
    }

    enum Outcome {
        case route(GroupPrivacy.Route)
        case archive(GroupPrivacy.Grant)
        case changed
    }

    let id: UUID
    @Published private(set) var request: ConversationLock.Request
    private weak var groups: XauGroups?
    private weak var profile: XauProfile?
    private let purpose: Purpose
    private let original: GroupPrivacy
    private let finish: (Outcome) -> Void

    init?(_ purpose: Purpose, groups: XauGroups, profile: XauProfile,
          finish: @escaping (Outcome) -> Void = { _ in }) {
        guard let state = groups.privacy, state.owner == groups.owner,
              state.owner == profile.slotID, profile.name != nil else { return nil }
        let identifier = UUID()
        self.id = identifier
        self.groups = groups
        self.profile = profile
        self.purpose = purpose
        self.original = state
        self.finish = finish
        let scope: ConversationLock.Scope
        let expected: ConversationLock.Stamp?
        let action: ConversationLock.Action
        switch purpose {
        case .lock(let room):
            guard groups.knownRoom(room), !state.hidden.contains(room) else { return nil }
            scope = .init(owner: state.owner, group: room)
            expected = state.locks[room]
            action = expected == nil ? .setup : .remove
        case let .open(room, grant):
            guard groups.knownRoom(room), let lock = state.locks[room],
                  state.accepts(.init(room: room, owner: state.owner, session: state.session,
                                      grant: grant, lock: lock)) else { return nil }
            scope = .init(owner: state.owner, group: room)
            expected = lock
            action = .open(UUID())
        case .archive, .browse, .configure:
            if case let .archive(room, hidden) = purpose {
                guard groups.knownRoom(room), state.hidden.contains(room) != hidden else { return nil }
            }
            if case .browse = purpose, state.archive == nil { return nil }
            scope = .init(owner: state.owner, archivePIN: state.archive?.pin ?? identifier)
            expected = state.archiveStamp
            action = expected == nil ? .setup : .open(UUID())
        }
        request = .init(id: UUID(), scope: scope, session: state.session, expected: expected, action: action)
    }

    var lockUnavailable: Bool { !current(request) }
    func staysOpen(after previous: ConversationLock.Request) -> Bool { previous.id != request.id }

    var linkedArchivePIN: Bool { request.scope.archive && original.archiveStamp?.method == .appPIN }

    var protectionAction: XauProtectionAction {
        switch purpose {
        case .lock(let room): .lock(creating: original.locks[room] == nil)
        case .archive(_, let hidden): .archive(hiding: hidden)
        case .configure: .configureArchive(existing: original.archiveStamp != nil)
        case .browse, .open: .open
        }
    }

    func current(_ request: ConversationLock.Request) -> Bool {
        guard self.request == request, !Task.isCancelled, protectionAction.allowed(by: .current),
              UIApplication.shared.applicationState == .active, UIApplication.shared.isProtectedDataAvailable,
              profile?.slotID == original.owner, profile?.name != nil,
              let groups, groups.owner == original.owner, let latest = groups.privacy,
              latest.session == original.session, latest.archive == original.archive,
              latest.archiveStamp == original.archiveStamp else { return false }
        switch purpose {
        case .lock(let room), .open(let room, _), .archive(let room, _):
            return groups.knownRoom(room) && latest.locks[room] == original.locks[room]
        case .browse, .configure: return true
        }
    }

    func applyLock(_ requested: ConversationLock.Request, with credential: ConversationLock.Credential) async throws {
        guard current(requested), let groups else { throw ConversationLock.Issue.unavailable }
        let owner = original.owner
        let permit = groups.privacyPermit
        let store = ConversationLockStore.shared
        let stamp = try await store.apply(requested, with: credential) { [weak self] in
            self?.current(requested) == true
        }
        // Reflect durable changes even if the sheet closed during the write.
        if case .lock(let room) = purpose {
            groups.didSetGroupLock(stamp, room: room, owner: owner)
            if !Task.isCancelled { finish(.changed) }
            return
        }
        guard let stamp, current(requested) else { throw ConversationLock.Issue.unavailable }
        switch purpose {
        case .lock: break
        case let .open(room, grant):
            let route = GroupPrivacy.Route(room: room, owner: owner, session: original.session,
                                           grant: grant, lock: stamp)
            guard groups.authorized(route) else { throw ConversationLock.Issue.unavailable }
            finish(.route(route))
        case .browse:
            guard let revision = original.archive?.revision else { throw ConversationLock.Issue.unavailable }
            finish(.archive(.init(owner: owner, session: original.session, revision: revision)))
        case .configure, .archive:
            if case .configure = purpose, requested.expected != nil {
                // Require the existing archive credential before choosing a
                // replacement. Keep the old credential if the user cancels.
                request = .init(id: UUID(), scope: .init(owner: owner, archivePIN: id),
                                session: original.session, expected: nil, action: .setup)
                return
            }
            let next: GroupArchive
            if case let .archive(room, hidden) = purpose {
                let base = original.archive ?? GroupArchive(revision: UUID(), pin: id, entries: [])
                guard let key = original.keys[room] else { throw ConversationLock.Issue.unavailable }
                next = try base.changing(key, hidden: hidden)
            } else {
                next = GroupArchive(revision: UUID(), pin: id, entries: original.archive?.entries ?? [])
            }
            do {
                try await GroupArchiveStore.shared.replace(original.archive, with: next, owner: owner, permit: permit)
            } catch {
                if requested.expected == nil { try? await store.discardRetiredArchivePIN(requested.scope) }
                throw error
            }
            groups.didSetGroupArchive(next, stamp: stamp, owner: owner)
            if let previous = original.archive, previous.pin != next.pin {
                try? await store.discardRetiredArchivePIN(.init(owner: owner, archivePIN: previous.pin))
            }
            if !Task.isCancelled { finish(.changed) }
        }
    }
}
