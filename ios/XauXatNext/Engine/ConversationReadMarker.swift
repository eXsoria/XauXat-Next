import Foundation
import Security

/// The history is append-only. A read marker refers to an incoming ID only.
/// Local visibility never produces a network receipt or changes the outbox.
struct ConversationReadMarker: Sendable {
    struct Tail: Equatable, Sendable {
        let session: UUID
        let incoming: Data

        static func isVisible(end: CGFloat, height: CGFloat) -> Bool {
            end > 0 && height > 0 && end <= height + 0.5
        }

        func visible(end: CGFloat, height: CGFloat) -> Tail? {
            Self.isVisible(end: end, height: height) ? self : nil
        }
    }

    private let session = UUID()
    private let account: String
    private var through: Data?

    private init(identity: DirectIdentity) {
        account = HistoryScope(environment: identity.environment, profile: identity.profile,
                               conversation: identity.conversation, paired: true).account
    }

    func unread(in rows: [XauHistory.Message]) -> Int {
        var count = 0
        for row in rows.reversed() where row.state == .received {
            if row.id == through { break }
            count += 1
        }
        return count
    }

    func tail(in rows: [XauHistory.Message]) -> Tail? {
        guard let last = rows.last(where: { $0.state == .received }), last.id != through else { return nil }
        return Tail(session: session, incoming: last.id)
    }

    mutating func mark(_ displayed: Tail, in rows: [XauHistory.Message]) -> Bool {
        guard displayed == tail(in: rows) else { return false }
        through = displayed.incoming
        save(displayed.incoming)
        return true
    }

    // Shared across model lifetimes so a quick lock/unlock cannot overtake
    // an already submitted write. Only the marker enters the Keychain value.
    private static let queue = DispatchQueue(label: "pt.exsoria.xauxat.next.read-marker")

    var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "pt.exsoria.xauxat.next.read-marker.v1",
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false
        ]
    }

    static func load(_ identity: DirectIdentity) async -> Self {
        await withCheckedContinuation { continuation in
            queue.async {
                var marker = Self(identity: identity)
                var request = marker.query
                request[kSecReturnData as String] = true
                var item: CFTypeRef?
                if SecItemCopyMatching(request as CFDictionary, &item) == errSecSuccess,
                   let id = item as? Data, id.count == 16 {
                    marker.through = id
                }
                continuation.resume(returning: marker)
            }
        }
    }

    private func save(_ id: Data) {
        Self.queue.async {
            let item = query
            let value = [kSecValueData as String: id]
            if SecItemUpdate(item as CFDictionary, value as CFDictionary) == errSecItemNotFound {
                var entry = item
                entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
                entry[kSecValueData as String] = id
                // Failure is conservative on reopen. Never weaken protection.
                SecItemAdd(entry as CFDictionary, nil)
            }
        }
    }
}
