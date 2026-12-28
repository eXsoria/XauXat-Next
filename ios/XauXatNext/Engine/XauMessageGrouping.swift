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

    struct GroupLine: Identifiable {
        let row: GroupResponse.Row
        let day: Date?
        let showsAuthor: Bool
        let closes: Bool
        var id: String { row.id }
    }

    /// The author header follows a change of speaker. A pause alone adds
    /// space and a tail without repeating the name on the next message.
    static func groupLines(_ rows: [GroupResponse.Row], calendar: Calendar = .current) -> [GroupLine] {
        var day: Date?
        return rows.indices.map { index in
            let row = rows[index]
            let previous = index > 0 ? rows[index - 1] : nil
            let next = index + 1 < rows.count ? rows[index + 1] : nil
            let first = row.date.flatMap { date in
                day.map { calendar.isDate($0, inSameDayAs: date) } == true ? nil : date
            }
            if let first { day = first }
            let showsAuthor = !row.outgoing && (first != nil || row.author.isEmpty ||
                previous?.outgoing != false || previous?.author != row.author || previous?.name != row.name)
            let ends = next.map { other in
                if !row.outgoing && (row.author.isEmpty || row.author != other.author || row.name != other.name) {
                    return true
                }
                if let date = row.date, let later = other.date, !calendar.isDate(date, inSameDayAs: later) {
                    return true
                }
                return closes(outgoing: row.outgoing, at: row.date, next: (other.outgoing, other.date))
            } ?? true
            return GroupLine(row: row, day: first, showsAuthor: showsAuthor, closes: ends)
        }
    }

    static func groupWidth(in container: CGFloat) -> CGFloat { max(0, (container - 28) * 0.84 - 42) }

    /// Room below a row.
    static func gap(closes: Bool) -> CGFloat { closes ? 10 : 2 }

    /// The widest a bubble gets in a conversation of this width.
    static func width(in container: CGFloat) -> CGFloat { max(0, (container - 32) * 0.84) }
}
