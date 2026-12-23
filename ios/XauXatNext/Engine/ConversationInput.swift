import Foundation

/// One draft per unlocked conversation. Separate a submitted message before
/// dispatching any work so the next keystroke always belongs to the next draft.
struct ConversationInput {
    var text = ""
    private(set) var saving = false
    private(set) var rejected: String?
    private var awaitingDispatch: String?

    init(text: String = "", rejected: String? = nil) {
        self.text = text
        self.rejected = rejected
    }

    var canSubmit: Bool {
        !saving && rejected == nil && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    mutating func submit() -> String? {
        // Same UTF-8 upper bound as chat::MAX_BODY. Refuse before removing
        // the recoverable draft. Rust also checks the encoded envelope.
        guard canSubmit, text.utf8.count <= 13_380 else { return nil }
        let submitted = text
        text = ""
        saving = true
        awaitingDispatch = submitted
        return submitted
    }

    // Before the handoff the engine cannot have saved this submission. After
    // it, a lock must preserve only the next draft, even for an identical text.
    mutating func takeSubmission() -> String? {
        defer { awaitingDispatch = nil }
        return awaitingDispatch
    }

    mutating func cancelUndispatched() -> Bool {
        guard let awaitingDispatch else { return false }
        complete(rejecting: awaitingDispatch)
        return true
    }

    // Called only for a matching session. Uncertain writes must be reconciled
    // by reopening the history, never turned back into a sendable draft.
    mutating func complete(rejecting original: String? = nil) {
        guard saving else { return }
        saving = false
        awaitingDispatch = nil
        if let original {
            if text.isEmpty { text = original }
            else { rejected = original }
        }
    }

    mutating func resolveRejection(keep: Bool) {
        guard let rejected else { return }
        if keep { text = text.isEmpty ? rejected : rejected + "\n" + text }
        self.rejected = nil
    }
}

/// The current snapshot is append-only. Pin the lower bound while reading,
/// so a new message or receipt cannot evict the row at the top of the screen.
struct ConversationWindow {
    static let batch = 48
    private(set) var lowerBound: Int
    private(set) var following = true

    init(count: Int, openingAt index: Int? = nil) {
        lowerBound = max(0, count - Self.batch)
        if let index, (0..<count).contains(index) {
            // Include the row before SwiftUI tries to scroll to its ID. Leave
            // context above it for someone scrolling back from a search hit.
            lowerBound = min(lowerBound, max(0, index - Self.batch / 2))
            following = false
        }
    }

    mutating func showEarlier(before start: Int? = nil) {
        lowerBound = max(0, (start ?? lowerBound) - Self.batch)
        following = false
    }

    // The search overlay has its own scroll position. Changes in keyboard
    // height or the received row count beneath it cannot change the bookmark.
    mutating func setAtEnd(_ atEnd: Bool, covered: Bool) {
        guard !covered else { return }
        following = atEnd
    }

    func followsTail(covered: Bool) -> Bool { !covered && following }

    mutating func jumpToLatest(count: Int) {
        self = Self(count: count)
    }

    func rows<Row>(in matches: [Row]) -> ArraySlice<Row> {
        // An edit can remove search hits without changing the query. Keep
        // at least the last page visible without moving the history bookmark.
        matches.dropFirst(min(lowerBound, max(0, matches.count - Self.batch)))
    }

    static func matches<Row>(_ rows: [Row], query: String, text: KeyPath<Row, String>) -> [Row] {
        guard !query.isEmpty else { return rows }
        return rows.filter { $0[keyPath: text].localizedStandardContains(query) }
    }
}
