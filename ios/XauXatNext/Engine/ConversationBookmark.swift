import Foundation

extension ConversationWindow {
    static func matches(_ rows: [XauHistory.Message], query: String) -> [XauHistory.Message] {
        guard !query.isEmpty else { return rows }
        return rows.filter { $0.timed == nil && !$0.markedDeleted && $0.displayText.localizedStandardContains(query) }
    }
}

/// One per unlocked chat. Keeps only a direction-scoped ID, never message
/// text, an index into an old snapshot, or the user's search query.
final class ConversationBookmark {
    typealias Row = XauHistory.Message
    private(set) var first: Row.RowID?

    func record(_ top: Row.RowID?, atEnd: Bool, covered: Bool) {
        guard !covered else { return }
        if atEnd {
            first = nil
        } else if let top {
            first = top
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

    // The top bubble can disappear while the timeline is covered by search.
    // Keep the closest surviving row below it, or the one immediately above.
    func reconcile(from old: [Row], to rows: [Row]) {
        guard let first, !rows.contains(where: { $0.rowID == first }),
              let index = old.firstIndex(where: { $0.rowID == first }) else { return }
        let present = Set(rows.map(\.rowID))
        self.first = old[(index + 1)...].first(where: { present.contains($0.rowID) })?.rowID
            ?? old[..<index].last(where: { present.contains($0.rowID) })?.rowID
    }

    func visible(in rows: [Row], window: ConversationWindow) -> ArraySlice<Row> {
        let visible = window.rows(in: rows)
        guard !window.following, let first,
              let earlier = rows[..<visible.startIndex].firstIndex(where: { $0.rowID == first })
        else { return visible }
        return rows[earlier...]
    }
}

/// SwiftUI combines the geometry of the rows currently being laid out.
/// A partially visible bubble still identifies the reader's place.
struct ConversationViewport: Equatable {
    typealias ID = XauHistory.Message.RowID
    private(set) var first: ID?
    private var offset = CGFloat.infinity
    var atEnd = false

    init(atEnd: Bool = false) { self.atEnd = atEnd }

    init(end: CGFloat, height: CGFloat) {
        atEnd = ConversationReadMarker.Tail.isVisible(end: end, height: height)
    }

    init(row: ID, minY: CGFloat, maxY: CGFloat, height: CGFloat) {
        guard height > 0, maxY > 0, minY < height, maxY > minY else { return }
        first = row
        offset = minY
    }

    mutating func combine(_ other: Self) {
        atEnd = atEnd || other.atEnd
        if other.offset < offset {
            offset = other.offset
            first = other.first
        }
    }

    // Changes inside the same row don't require writing to the bookmark.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.first == rhs.first && lhs.atEnd == rhs.atEnd
    }
}
