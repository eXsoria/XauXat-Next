import CryptoKit
import Foundation

/// One snapshot per direct message. Ownership is independent of who sent the message.
struct ConversationReactions: Equatable, Sendable {
    // XauXat 0.0.1 MREmojiChar order. The protocol uses a plain heart.
    enum Emoji: String, CaseIterable, Sendable {
        case up = "👍", down = "👎", smile = "😀", laugh = "😂"
        case sad = "😢", heart = "❤", launch = "🚀", check = "✅"

        var glyph: String { self == .heart ? "❤️" : rawValue }
    }

    struct Wire: Decodable {
        let emoji: String
        let mine: Bool
        let peer: Bool
    }

    struct Entry: Identifiable, Equatable, Sendable {
        let emoji: Emoji
        let mine: Bool
        let peer: Bool
        var id: Emoji { emoji }
        var total: Int { mine && peer ? 2 : 1 }
    }

    private static let limit = 3
    private(set) var entries: [Entry] = []
    private(set) var enabled = false
    let pending: Bool

    init(_ wire: [Wire] = [], enabled: Bool = false, pending: Bool = false) {
        self.pending = pending
        // Ignore an inconsistent reaction list without losing the message.
        guard wire.count <= 2 * Self.limit,
              wire.filter(\.mine).count <= Self.limit, wire.filter(\.peer).count <= Self.limit else { return }
        var parsed: [Entry] = []
        for value in wire {
            let symbol = value.emoji == Emoji.heart.glyph ? Emoji.heart.rawValue : value.emoji
            guard value.mine || value.peer, let emoji = Emoji(rawValue: symbol),
                  !parsed.contains(where: { $0.emoji == emoji }) else { return }
            parsed.append(Entry(emoji: emoji, mine: value.mine, peer: value.peer))
        }
        entries = parsed
        self.enabled = enabled && !pending
    }

    var available: [Emoji] {
        guard enabled else { return [] }
        let mine = entries.filter(\.mine).map(\.emoji)
        guard mine.count < Self.limit else { return [] }
        return Emoji.allCases.filter { !mine.contains($0) }
    }

    /// Keep a fingerprint of the exact UTF-8 bytes the user saw. The menu
    /// and badge actions outlive a render and must never retain message text.
    struct Selection {
        let target: XauHistory.Message.RowID
        let reactions: ConversationReactions
        private let fingerprint: Data?

        init(_ row: XauHistory.Message) {
            target = row.rowID
            reactions = row.markedDeleted ? ConversationReactions() : row.reactions
            fingerprint = row.reactions.enabled && row.canReply
                ? Data(SHA256.hash(data: Data(row.text.utf8))) : nil
        }

        var available: [Emoji] { fingerprint == nil ? [] : reactions.available }

        func change(_ emoji: Emoji) -> Change? {
            guard let fingerprint else { return nil }
            let mine = reactions.entries.contains { $0.emoji == emoji && $0.mine }
            guard mine || available.contains(emoji) else { return nil }
            return Change(target: target, emoji: emoji, add: !mine, fingerprint: fingerprint)
        }
    }

    /// A delayed second tap must never toggle the new state back or follow
    /// an ID to the other direction. Rust checks expected again on enqueue.
    struct Change: Equatable, Sendable {
        let target: XauHistory.Message.RowID
        let emoji: Emoji
        let add: Bool
        fileprivate let fingerprint: Data

        func command(in rows: [XauHistory.Message]) -> [String: String]? {
            guard let row = rows.first(where: { $0.rowID == target }),
                  Selection(row).change(emoji) == self else { return nil }
            return ["op": "react", "id": target.bytes.base64EncodedString(),
                    "direction": target.outgoing ? "sent" : "received",
                    "emoji": emoji.rawValue, "action": add ? "add" : "remove",
                    "expected": row.text]
        }
    }
}
