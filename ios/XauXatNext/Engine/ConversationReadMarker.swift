import Foundation
import Security

/// A read marker refers only to the incoming direction.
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
    private var predecessor: Data?
    private static let fallbackTag = Data("XRM2".utf8)

    // Keep only identifiers across the Keychain call. A failed erasure
    // still finds the original marker first when scanning from the end.
    struct ErasureCheckpoint: Sendable {
        fileprivate let marker: ConversationReadMarker
        fileprivate let value: Data

        func persist(write: @escaping @Sendable (ConversationReadMarker, Data) -> OSStatus = {
            $0.write($1)
        }) async -> ConversationReadMarker? {
            await withCheckedContinuation { continuation in
                ConversationReadMarker.queue.async {
                    let result = write(marker, value)
                    continuation.resume(returning: result == errSecSuccess ? marker : nil)
                }
            }
        }
    }

    func prepareToErase(_ target: XauHistory.Message.RowID, in rows: [XauHistory.Message]) -> ErasureCheckpoint? {
        guard !target.outgoing, let index = rows.lastIndex(where: {
            $0.state == .received && ($0.id == through || $0.id == predecessor)
        }), rows[index].rowID == target,
              let earlier = rows[..<index].last(where: { $0.state == .received && $0.timed == nil }) else { return nil }
        var proposed = self
        proposed.through = target.bytes
        proposed.predecessor = earlier.id
        return ErasureCheckpoint(marker: proposed, value: Self.fallbackTag + target.bytes + earlier.id)
    }

    private init(identity: DirectIdentity) {
        account = HistoryScope(environment: identity.environment, profile: identity.profile,
                               conversation: identity.conversation, paired: true).account
    }

    func unread(in rows: [XauHistory.Message]) -> Int {
        // A disappearing row cannot be the durable boundary for ordinary
        // messages. Its own first visible read is tracked by the engine.
        var count = rows.filter { $0.unopenedTimer }.count
        for row in rows.reversed() where row.state == .received && row.timed == nil {
            if row.id == through || row.id == predecessor { break }
            count += 1
        }
        return count
    }

    func tail(in rows: [XauHistory.Message]) -> Tail? {
        guard let last = rows.last(where: { $0.state == .received && $0.timed == nil }),
              last.id != through, last.id != predecessor else { return nil }
        return Tail(session: session, incoming: last.id)
    }

    mutating func mark(_ displayed: Tail, in rows: [XauHistory.Message]) -> Bool {
        guard displayed == tail(in: rows) else { return false }
        through = displayed.incoming
        predecessor = nil
        Self.queue.async { [self] in _ = write(displayed.incoming) }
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
                   let data = item as? Data {
                    if data.count == 16 {
                        marker.through = data
                    } else if data.count == fallbackTag.count + 32, data.starts(with: fallbackTag) {
                        marker.through = Data(data.dropFirst(fallbackTag.count).prefix(16))
                        marker.predecessor = Data(data.suffix(16))
                    }
                }
                continuation.resume(returning: marker)
            }
        }
    }

    static func discardForDeletedContact(_ identity: DirectIdentity) async throws {
        let status: OSStatus = await withCheckedContinuation { continuation in
            queue.async {
                let marker = Self(identity: identity)
                continuation.resume(returning: SecItemDelete(marker.query as CFDictionary))
            }
        }
        guard status == errSecSuccess || status == errSecItemNotFound else { throw PairedFailure.unavailable }
    }

    private func write(_ data: Data) -> OSStatus {
        let item = query
        let value = [kSecValueData as String: data]
        let updated = SecItemUpdate(item as CFDictionary, value as CFDictionary)
        guard updated == errSecItemNotFound else { return updated }
        var entry = item
        entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        entry[kSecValueData as String] = data
        return SecItemAdd(entry as CFDictionary, nil)
    }
}
