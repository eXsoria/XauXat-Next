import Foundation

extension ConversationWindow {
    static func matches(_ rows: [XauHistory.Message], query: String) -> [XauHistory.Message] {
        guard !query.isEmpty else { return rows }
        return rows.filter { $0.timed == nil && !$0.markedDeleted && $0.displayText.localizedStandardContains(query) }
    }
}

/// One per unlocked chat. Keeps only an ID scoped by event kind and message
/// direction, never text, names, old snapshot indexes, or the search query.
final class ConversationBookmark {
    typealias Row = XauHistory.Message
    private(set) var firstEntry: ConversationEntry.ID?
    var first: Row.RowID? { firstEntry?.rowID }

    func record(_ top: Row.RowID?, atEnd: Bool, covered: Bool) {
        record(entry: top.map(ConversationEntry.ID.text), atEnd: atEnd, covered: covered)
    }

    func record(entry top: ConversationEntry.ID?, atEnd: Bool, covered: Bool) {
        guard !covered else { return }
        if atEnd {
            firstEntry = nil
        } else if let top {
            firstEntry = top
        }
    }

    // A received edit can change the visible text between rendering a hit
    // and tapping it. Recheck the latest snapshot before moving the bookmark.
    func openResult(_ id: Row.RowID, in rows: [Row], query: String) -> Bool {
        guard !query.isEmpty, ConversationWindow.matches(rows, query: query).contains(where: { $0.rowID == id })
        else { return false }
        record(id, atEnd: false, covered: false)
        return true
    }

    func opening(entries: ConversationEntry.History, unread: Int) -> Int? {
        if case let .rename(id) = firstEntry,
           let index = entries.changes.firstIndex(where: { $0.id == id }) {
            return entries.changes[index].afterRows + index
        }
        guard let index = opening(in: entries.rows, unread: unread) else { return nil }
        return index + entries.changes.prefix(while: { $0.afterRows <= index }).count
    }

    func opening(in rows: [Row], unread: Int) -> Int? {
        if let first, let index = rows.firstIndex(where: { $0.rowID == first }) {
            return index
        }
        guard unread > 0 else { return nil }
        let unopened = rows.indices.filter { rows[$0].unopenedTimer }
        var remaining = unread - unopened.count
        for index in rows.indices.reversed() where rows[index].state == .received && rows[index].timed == nil {
            remaining -= 1
            if remaining == 0 { return min(index, unopened.first ?? index) }
        }
        return unopened.first
    }

    // A message may be erased or a notice evicted while search covers the
    // timeline. Keep the nearest surviving entry below it or just above it.
    func reconcile(from old: [Row], to rows: [Row],
                   oldChanges: [ContactNameChange] = [], changes: [ContactNameChange] = []) {
        guard let firstEntry else { return }
        switch firstEntry {
        case .text(let id) where rows.contains(where: { $0.rowID == id }): return
        case .rename(let id) where changes.contains(where: { $0.id == id }): return
        default: break
        }
        let previous = ConversationEntry.ordered(old, changes: oldChanges).map(\.id)
        guard let index = previous.firstIndex(of: firstEntry) else {
            self.firstEntry = nil
            return
        }
        let present = Set(ConversationEntry.ordered(rows, changes: changes).map(\.id))
        self.firstEntry = previous[(index + 1)...].first(where: present.contains)
            ?? previous[..<index].last(where: present.contains)
    }

    func visible(in rows: [Row], window: ConversationWindow) -> ArraySlice<Row> {
        visible(rows, window: window) { .text($0.rowID) }
    }

    func visible(entries: ConversationEntry.History, window: ConversationWindow) -> Slice<ConversationEntry.History> {
        visible(entries, window: window) { $0.id }
    }

    private func visible<Rows: RandomAccessCollection>(_ rows: Rows, window: ConversationWindow,
                                                      id: (Rows.Element) -> ConversationEntry.ID) -> Rows.SubSequence {
        let visible = window.rows(in: rows)
        guard !window.following, let firstEntry,
              let earlier = rows[..<visible.startIndex].firstIndex(where: { id($0) == firstEntry })
        else { return visible }
        return rows[earlier...]
    }
}

/// SwiftUI combines the geometry of the rows currently being laid out.
/// A partially visible bubble still identifies the reader's place.
struct ConversationViewport: Equatable {
    typealias ID = XauHistory.Message.RowID
    private(set) var firstEntry: ConversationEntry.ID?
    var first: ID? { firstEntry?.rowID }
    private var offset = CGFloat.infinity
    var atEnd = false

    init(atEnd: Bool = false) { self.atEnd = atEnd }

    init(end: CGFloat, height: CGFloat) {
        atEnd = ConversationReadMarker.Tail.isVisible(end: end, height: height)
    }

    init(row: ID, minY: CGFloat, maxY: CGFloat, height: CGFloat) {
        self.init(entry: .text(row), minY: minY, maxY: maxY, height: height)
    }

    init(entry: ConversationEntry.ID, minY: CGFloat, maxY: CGFloat, height: CGFloat) {
        guard height > 0, maxY > 0, minY < height, maxY > minY else { return }
        firstEntry = entry
        offset = minY
    }

    mutating func combine(_ other: Self) {
        atEnd = atEnd || other.atEnd
        if other.offset < offset {
            offset = other.offset
            firstEntry = other.firstEntry
        }
    }

    // Changes inside the same row don't require writing to the bookmark.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.firstEntry == rhs.firstEntry && lhs.atEnd == rhs.atEnd
    }
}
