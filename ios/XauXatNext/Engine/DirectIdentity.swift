import Foundation
import Security
import Darwin

// Storage scope only. Never publish any of these values in an invitation.
// Each accepted invitation must have its own conversation UUID.
struct DirectIdentity: Codable, Hashable, Sendable {
    let environment: UUID
    let profile: UUID
    let conversation: UUID
}

// Separate Keychain namespaces for local and paired conversations.
actor LocalThreadSlot {
    static let shared = LocalThreadSlot(account: "local-thread")
    static let paired = LocalThreadSlot(account: "paired-thread", paired: true)
    let account: String
    let pairedNamespace: Bool

    init(account: String, paired: Bool = false) {
        self.account = account
        self.pairedNamespace = paired
    }

    nonisolated var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: pairedNamespace ? "pt.exsoria.xauxat.next.index.v3" : "pt.exsoria.xauxat.next.local.v2",
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false
        ]
    }

    func hasStoredIdentity() throws -> Bool { try read() != nil }

    // Cancelling a contact rotates its address before the next invitation.
    // Opening the composer can also leave a pending key without a history.
    // Neither warrants a background receiver. A missing committed directory
    // still belongs to recovery, as does any ambiguous or unreadable state.
    func needsPairedRestore() throws -> Bool {
        guard pairedNamespace else { throw XauHistory.Failure.unavailable }
        guard let identity = try read()?.first else { return false }
        let scope = HistoryScope(environment: identity.environment, profile: identity.profile,
                                 conversation: identity.conversation, paired: true)
        let root = try scope.directory()
        var attributes = stat()
        if lstat(root.appendingPathComponent("current").path, &attributes) == 0 || errno != ENOENT {
            return true
        }
        var request = scope.query
        request[kSecReturnAttributes as String] = true
        var item: CFTypeRef?
        switch SecItemCopyMatching(request as CFDictionary, &item) {
        case errSecSuccess:
            let marker = (item as? [String: Any])?[kSecAttrGeneric as String] as? Data
            return marker != Data([0])
        case errSecItemNotFound:
            return lstat(root.path, &attributes) == 0 || errno != ENOENT
        default:
            throw XauHistory.Failure.unavailable
        }
    }

    func resolve() throws -> DirectIdentity {
        if let stored = try read()?.first { return stored }
        let identity = DirectIdentity(environment: UUID(), profile: UUID(), conversation: UUID())
        var entry = query
        entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        entry[kSecValueData as String] = try JSONEncoder().encode(identity)
        switch SecItemAdd(entry as CFDictionary, nil) {
        case errSecSuccess:
            return identity
        case errSecDuplicateItem:
            if let stored = try read()?.first { return stored }
            throw XauHistory.Failure.unavailable
        default:
            throw XauHistory.Failure.unavailable
        }
    }

    // The first entry is current. Earlier scopes remain addressable even
    // after a reinstall, without replacing their keys or touching their files.
    func entries() throws -> [DirectIdentity] {
        guard let stored = try read() else { throw XauHistory.Failure.unavailable }
        return stored
    }

    func missingDirectory(for identity: DirectIdentity) throws -> Bool {
        let scope = HistoryScope(environment: identity.environment, profile: identity.profile,
                                 conversation: identity.conversation, paired: pairedNamespace)
        let directory = try scope.directory()
        var attributes = stat()
        // fileExists can also return false for permission errors.
        guard lstat(directory.path, &attributes) != 0, errno == ENOENT else { return false }
        var request = scope.query
        request[kSecReturnAttributes as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
              let record = item as? [String: Any],
              record[kSecAttrGeneric as String] as? Data == Data([1]) else { return false }
        // A pending creation or an inaccessible key is not a lost directory.
        var key = try scope.loadKey()
        key.resetBytes(in: 0..<key.count)
        return true
    }

    // Caller must have confirmed the specific scope. Recheck both the active
    // slot and the directory after confirmation, without an actor suspension.
    func startAnother(afterConfirmationFor identity: DirectIdentity) throws -> DirectIdentity {
        let stored = try entries()
        guard stored.first == identity, try missingDirectory(for: identity) else {
            throw XauHistory.Failure.unavailable
        }
        return try advance(stored)
    }

    // Called after explicit abandonment and rechecking the encrypted phase.
    // Do not remove any credentials or reuse an earlier conversation UUID.
    func abandonInvitation(_ identity: DirectIdentity) throws -> DirectIdentity {
        let stored = try entries()
        guard pairedNamespace, stored.first == identity else { throw XauHistory.Failure.unavailable }
        return try advance(stored)
    }

    private func advance(_ stored: [DirectIdentity]) throws -> DirectIdentity {
        let next = DirectIdentity(environment: UUID(), profile: UUID(), conversation: UUID())
        let updated = [kSecValueData as String: try JSONEncoder().encode([next] + stored)]
        guard !Task.isCancelled,
              SecItemUpdate(query as CFDictionary, updated as CFDictionary) == errSecSuccess else {
            throw XauHistory.Failure.unavailable
        }
        return next
    }

    private func read() throws -> [DirectIdentity]? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data else {
            throw XauHistory.Failure.unavailable
        }
        let decoder = JSONDecoder()
        if let initial = try? decoder.decode(DirectIdentity.self, from: bytes) { return [initial] }
        guard let stored = try? decoder.decode([DirectIdentity].self, from: bytes),
              !stored.isEmpty, Set(stored).count == stored.count else { throw XauHistory.Failure.unavailable }
        return stored
    }
}
