import Foundation

/// The UI stores row ids and version checks, never the selected plaintext.
/// A selection is bound to the unlocked conversation which displayed it.
struct ConversationSelection {
    typealias Row = XauHistory.Message
    typealias ID = Row.RowID
    static let eraseLimit = 200
    static let forwardLimit = 20

    private struct Entry {
        let removal: ConversationErasure
        let export: ConversationExport?
    }

    let session: ConversationBookmark
    private(set) var version = UUID()
    private var entries: [ID: Entry] = [:]
    var ids: Set<ID> { Set(entries.keys) }
    var count: Int { entries.count }

    init(_ session: ConversationBookmark) { self.session = session }

    mutating func toggle(_ row: Row) {
        if entries.removeValue(forKey: row.rowID) == nil {
            guard count < Self.eraseLimit, let erase = ConversationErasure(row) else { return }
            let export = ConversationExport(row, part: row.attachment == nil ? .text : .attachment)
            entries[row.rowID] = Entry(removal: erase, export: export)
        }
        version = UUID()
    }

    mutating func retain(_ current: Set<ID>) {
        guard !ids.isSubset(of: current) else { return }
        entries = entries.filter { current.contains($0.key) }
        version = UUID()
    }

    func removals(in rows: [Row], for session: ConversationBookmark) -> [ConversationErasure]? {
        guard self.session === session, count > 0 else { return nil }
        var result: [ConversationErasure] = []
        for row in rows {
            guard let item = entries[row.rowID] else { continue }
            guard item.removal.command(in: [row]) != nil else { return nil }
            result.append(item.removal)
        }
        return result.count == count ? result : nil
    }

    func forwards(in rows: [Row], for session: ConversationBookmark) -> [ConversationExport]? {
        guard self.session === session, count > 0, count <= Self.forwardLimit else { return nil }
        var result: [ConversationExport] = []
        for row in rows {
            guard let item = entries[row.rowID] else { continue }
            guard let export = item.export, export.resolveForward(in: [row]) != nil else { return nil }
            result.append(export)
        }
        return result.count == count ? result : nil
    }
}
