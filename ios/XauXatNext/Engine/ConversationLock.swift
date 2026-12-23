import CryptoKit
import Foundation
import Security

enum ConversationLock {
    enum Method: String, Codable, Sendable { case appPIN, separatePIN }

    struct Scope: Equatable, Sendable {
        let owner: UUID
        let account: String
        let archive: Bool

        init(owner: UUID, identity: DirectIdentity) {
            self.owner = owner
            archive = false
            let history = HistoryScope(environment: identity.environment, profile: identity.profile,
                                       conversation: identity.conversation, paired: true)
            let bytes = Data(owner.uuidString.utf8) + Data(history.bytes)
            account = Data(SHA256.hash(data: bytes)).base64EncodedString()
        }

        init(owner: UUID, group: String) {
            self.owner = owner
            archive = false
            let bytes = Data("xauxat.next.group-lock.v1/\(owner)/\(group)".utf8)
            account = Data(SHA256.hash(data: bytes)).base64EncodedString()
        }

        init(owner: UUID, sharedVault: String) {
            self.owner = owner
            archive = false
            let bytes = Data("xauxat.next.shared-vault-lock.v1/\(owner)/\(sharedVault)".utf8)
            account = Data(SHA256.hash(data: bytes)).base64EncodedString()
        }

        init(owner: UUID, archivePIN: UUID) {
            self.owner = owner
            archive = true
            let bytes = Data("xauxat.next.group-archive-pin.v1/\(owner)/\(archivePIN)".utf8)
            account = Data(SHA256.hash(data: bytes)).base64EncodedString()
        }
    }

    struct Stamp: Codable, Equatable, Sendable {
        let id: UUID
        let method: Method
    }

    enum Action: Equatable, Sendable { case setup, remove, open(UUID) }

    struct Request: Identifiable, Equatable, Sendable {
        let id: UUID
        let scope: Scope
        let session: UUID
        let expected: Stamp?
        let action: Action
    }

    enum Issue: Error, Equatable {
        case denied(PINStatus), samePIN, unavailable
    }

    enum Credential: Sendable {
        case app(XauProfile.ConversationOwner)
        case setPIN(XauProfile.ConversationOwner, String)
        case separate(String)
    }
}

/// One lock per authenticated profile and direct history. A malformed or
/// inaccessible item must never be treated as an unlocked conversation.
actor ConversationLockStore {
    static let shared = ConversationLockStore()
    private typealias Issue = ConversationLock.Issue
    private typealias Scope = ConversationLock.Scope

    private struct Record: Codable, Equatable {
        let stamp: ConversationLock.Stamp
        var pin: ProfilePINRecord?
    }

    private func query(_ scope: Scope) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: scope.account,
            kSecAttrService as String: "pt.exsoria.xauxat.next.conversation-lock.v1",
            kSecAttrSynchronizable as String: false
        ]
    }

    private func read(_ scope: Scope) throws -> Record? {
        var request = query(scope)
        request[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data,
              let record = try? JSONDecoder().decode(Record.self, from: bytes) else { throw Issue.unavailable }
        switch record.stamp.method {
        case .appPIN:
            guard record.pin == nil else { throw Issue.unavailable }
        case .separatePIN:
            guard let pin = record.pin, pin.valid,
                  pin.sealed.count == proof(scope, record.stamp).count + 28 else { throw Issue.unavailable }
        }
        return record
    }

    private func save(_ record: Record, for scope: Scope, creating: Bool = false) throws {
        let data = try JSONEncoder().encode(record)
        let owner = XauBackupKeychain.tag(scope.owner)
        var item = query(scope)
        let status: OSStatus
        if creating {
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            item[kSecValueData as String] = data
            item[kSecAttrGeneric as String] = owner
            status = SecItemAdd(item as CFDictionary, nil)
        } else {
            status = SecItemUpdate(item as CFDictionary, [kSecValueData as String: data,
                                                          kSecAttrGeneric as String: owner] as CFDictionary)
        }
        guard status == errSecSuccess else { throw Issue.unavailable }
    }

    func stamp(for scope: ConversationLock.Scope) throws -> ConversationLock.Stamp? {
        try read(scope)?.stamp
    }

    func discardForDeletedContact(_ scope: ConversationLock.Scope) throws {
        try discard(scope)
    }

    func discardRetiredArchivePIN(_ scope: ConversationLock.Scope) throws {
        guard scope.archive else { throw Issue.unavailable }
        try discard(scope)
    }

    private func discard(_ scope: ConversationLock.Scope) throws {
        let status = SecItemDelete(query(scope) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Issue.unavailable }
    }

    func status(_ request: ConversationLock.Request) throws -> (PINStatus, ProfilePINRecord.Delay?) {
        guard let record = try read(request.scope), record.stamp == request.expected,
              var pin = record.pin else { throw Issue.unavailable }
        let status = pin.status(at: .now)
        if pin != record.pin { try save(Record(stamp: record.stamp, pin: pin), for: request.scope) }
        return (status, pin.delay)
    }

    private func proof(_ scope: Scope, _ stamp: ConversationLock.Stamp) -> Data {
        Data((scope.account + "/" + stamp.id.uuidString).utf8)
    }

    private func makePIN(_ pin: String, for scope: Scope, stamp: ConversationLock.Stamp) throws -> ProfilePINRecord {
        var bytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw Issue.unavailable
        }
        let salt = Data(bytes)
        let key = try XauProfile.conversationKey(pin, salt: salt)
        guard let sealed = try AES.GCM.seal(proof(scope, stamp), using: key).combined else {
            throw Issue.unavailable
        }
        return ProfilePINRecord(salt: salt, sealed: sealed)
    }

    /// Reserve a try durably before verification. Both opening and removing
    /// use this same record, including after process death or cancellation.
    private func verify(_ candidate: String, _ record: Record, scope: Scope) throws -> Record {
        guard var pin = record.pin else { throw Issue.unavailable }
        let now = PINClock.now
        guard let failure = pin.reserve(at: now) else {
            if pin != record.pin { try save(Record(stamp: record.stamp, pin: pin), for: scope) }
            throw Issue.denied(pin.status(at: now))
        }
        let reserved = Record(stamp: record.stamp, pin: pin)
        try save(reserved, for: scope)
        let key = try XauProfile.conversationKey(candidate, salt: pin.salt)
        let box = try AES.GCM.SealedBox(combined: pin.sealed)
        guard let data = try? AES.GCM.open(box, using: key), data == proof(scope, record.stamp) else {
            throw Issue.denied(failure)
        }
        return reserved
    }

    func apply(_ request: ConversationLock.Request, with credential: ConversationLock.Credential,
               current: @MainActor @Sendable () -> Bool) async throws -> ConversationLock.Stamp? {
        guard !Task.isCancelled, await current() else { throw Issue.unavailable }
        let scope = request.scope
        var original = try read(scope)
        guard original?.stamp == request.expected else { throw Issue.unavailable }
        let next: Record?
        switch request.action {
        case .setup:
            guard original == nil else { throw Issue.unavailable }
            switch credential {
            case let .app(owner) where owner.request == request:
                next = Record(stamp: .init(id: UUID(), method: .appPIN), pin: nil)
            case let .setPIN(owner, pin) where owner.request == request:
                guard try owner.accepts(pin) else { throw Issue.samePIN }
                let stamp = ConversationLock.Stamp(id: UUID(), method: .separatePIN)
                next = Record(stamp: stamp, pin: try makePIN(pin, for: scope, stamp: stamp))
            default: throw Issue.unavailable
            }
        case .open, .remove:
            guard let record = original else { throw Issue.unavailable }
            switch (record.stamp.method, credential) {
            case let (.appPIN, .app(owner)) where owner.request == request:
                break
            case let (.separatePIN, .separate(pin)):
                original = try verify(pin, record, scope: scope)
            default: throw Issue.unavailable
            }
            let cleared = record.pin.map { ProfilePINRecord(salt: $0.salt, sealed: $0.sealed) }
            next = request.action == .remove ? nil : Record(stamp: record.stamp, pin: cleared)
        }
        // A system prompt, app lock or profile change can race key derivation.
        // The second read also detects a concurrent attempt on this same lock.
        guard await current(), !Task.isCancelled, try read(scope) == original else { throw Issue.unavailable }
        switch credential {
        case .app(let owner), .setPIN(let owner, _): try owner.check()
        case .separate: break
        }
        if let next {
            if next != original { try save(next, for: scope, creating: original == nil) }
        } else {
            guard SecItemDelete(query(scope) as CFDictionary) == errSecSuccess else { throw Issue.unavailable }
        }
        return next?.stamp
    }
}

/// Redact messages even while this chat is open. The list and external
/// routes only receive metadata. Each visible destination has its own ID.
struct ConversationProtection {
    private(set) var stamp: ConversationLock.Stamp?
    private(set) var route: UUID?
    private var opened: PairedSnapshot?

    init(stamp: ConversationLock.Stamp? = nil) { self.stamp = stamp }

    var locked: Bool { stamp != nil }

    mutating func receive(_ full: PairedSnapshot) -> PairedSnapshot {
        guard locked else { return full }
        opened = route == nil ? nil : full
        return full.withoutMessages()
    }

    mutating func open(_ route: UUID, snapshot: PairedSnapshot) {
        guard locked else { return }
        self.route = route
        opened = snapshot
    }

    mutating func close() {
        route = nil
        opened = nil
    }

    func content(_ snapshot: PairedSnapshot?) -> PairedSnapshot? {
        locked ? opened : snapshot
    }

    func allows(_ target: UUID) -> Bool { !locked || route == target }
}
