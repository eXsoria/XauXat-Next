import Foundation
import Security

/// Muting affects the Chats total. The thread retains its unread count and
/// reading position. A missing Keychain item is the normal audible default.
enum ConversationMute: Equatable, Sendable {
    case audible, muted, unavailable

    var title: String {
        switch self {
        case .audible: return "Silenciar"
        case .muted: return "Reativar som"
        case .unavailable: return "Verificar som"
        }
    }

    var icon: String {
        switch self {
        case .audible: return "speaker.slash"
        case .muted: return "speaker.wave.2"
        case .unavailable: return "exclamationmark.triangle"
        }
    }

    func badge(unread: Int, locked: Bool) -> Int {
        self == .audible && !locked ? unread : 0
    }
}

/// A separate marker per owner and direct identity. Removing a conversation's
/// history keeps the choice. Removing the contact discards the marker.
actor ConversationMuteStore {
    static let shared = ConversationMuteStore()

    private func query(_ scope: ConversationLock.Scope) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: scope.account,
            kSecAttrService as String: "pt.exsoria.xauxat.next.conversation-mute.v1",
            kSecAttrSynchronizable as String: false
        ]
    }

    func read(_ scope: ConversationLock.Scope) -> ConversationMute {
        switch SecItemCopyMatching(query(scope) as CFDictionary, nil) {
        case errSecSuccess: return .muted
        case errSecItemNotFound: return .audible
        default: return .unavailable
        }
    }

    func change(_ current: ConversationMute, for scope: ConversationLock.Scope) -> ConversationMute {
        switch current {
        case .audible:
            var item = query(scope)
            item[kSecValueData as String] = Data([1])
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let result = SecItemAdd(item as CFDictionary, nil)
            return result == errSecSuccess || result == errSecDuplicateItem ? .muted : .unavailable
        case .muted:
            return remove(scope) ? .audible : .unavailable
        case .unavailable:
            // A retry only reads the choice. Never invert an unknown value.
            return read(scope)
        }
    }

    func remove(_ scope: ConversationLock.Scope) -> Bool {
        let result = SecItemDelete(query(scope) as CFDictionary)
        return result == errSecSuccess || result == errSecItemNotFound
    }
}
