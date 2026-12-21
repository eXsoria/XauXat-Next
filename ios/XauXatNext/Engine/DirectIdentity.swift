import Foundation
import Security

// Storage scope only. Never publish any of these values in an invitation.
// Each accepted invitation must have its own conversation UUID.
struct DirectIdentity: Codable, Hashable, Sendable {
    let environment: UUID
    let profile: UUID
    let conversation: UUID
}

// Only the standalone local thread uses this slot. A paired thread supplies
// its own DirectIdentity from the authenticated session instead.
actor LocalThreadSlot {
    static let shared = LocalThreadSlot(account: "local-thread")
    let account: String

    init(account: String) {
        self.account = account
    }

    nonisolated var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "pt.exsoria.xauxat.next.local.v2",
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false
        ]
    }

    func resolve() throws -> DirectIdentity {
        if let stored = try read() { return stored }
        let identity = DirectIdentity(environment: UUID(), profile: UUID(), conversation: UUID())
        var entry = query
        entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        entry[kSecValueData as String] = try JSONEncoder().encode(identity)
        switch SecItemAdd(entry as CFDictionary, nil) {
        case errSecSuccess:
            return identity
        case errSecDuplicateItem:
            if let stored = try read() { return stored }
            throw XauHistory.Failure.unavailable
        default:
            throw XauHistory.Failure.unavailable
        }
    }

    private func read() throws -> DirectIdentity? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data,
              let stored = try? JSONDecoder().decode(DirectIdentity.self, from: bytes) else {
            throw XauHistory.Failure.unavailable
        }
        return stored
    }
}
