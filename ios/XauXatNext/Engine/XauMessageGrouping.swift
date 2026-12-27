// Rules of ChatView.swift (getItemSeparation, chatItemListView) and
// ChatItemClipShape.swift, eXsoria/XauXat 67d15d13a. See ios/NOTICE.md.
import CoreGraphics
import Foundation

/// Consecutive messages of the same side, at most a minute apart, form a
/// group: they sit close together and only the last one has a tail.
enum XauMessageGrouping {
    static let interval: TimeInterval = 60

    /// Whether a message is the last of its group, given what follows it.
    /// Nothing, a notice or a message of the other side all end the group.
    static func closes(outgoing: Bool, at date: Date?, next: (outgoing: Bool, date: Date?)?) -> Bool {
        guard let next, next.outgoing == outgoing else { return true }
        guard let date, let later = next.date else { return false }
        return later.timeIntervalSince(date) > interval
    }

    /// The entries that end a group. A notice always stands apart.
    static func closing(_ entries: [ConversationEntry]) -> Set<ConversationEntry.ID> {
        var result = Set<ConversationEntry.ID>()
        for (index, entry) in entries.enumerated() {
            guard let row = entry.message else { result.insert(entry.id); continue }
            let next = index + 1 < entries.count ? entries[index + 1] : nil
            let following = next.map { $0.message.map { (outgoing: $0.rowID.outgoing, date: $0.createdAt) } }
            let ends: Bool
            switch following {
            case .none: ends = true
            case .some(.none): ends = true
            case .some(.some(let message)):
                ends = closes(outgoing: row.rowID.outgoing, at: row.createdAt, next: message)
            }
            if ends { result.insert(entry.id) }
        }
        return result
    }

    /// Room below a row.
    static func gap(closes: Bool) -> CGFloat { closes ? 10 : 2 }

    /// The widest a bubble gets in a conversation of this width.
    static func width(in container: CGFloat) -> CGFloat { max(0, (container - 32) * 0.84) }
}
