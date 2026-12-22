import Foundation

/// One draft per unlocked conversation. Separate a submitted message before
/// dispatching any work so the next keystroke always belongs to the next draft.
struct ConversationInput {
    var text = ""
    private(set) var saving = false
    private(set) var rejected: String?

    var canSubmit: Bool {
        !saving && rejected == nil && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    mutating func submit() -> String? {
        guard canSubmit else { return nil }
        let submitted = text
        text = ""
        saving = true
        return submitted
    }

    // Called only for a matching session. Uncertain writes must be reconciled
    // by reopening the history, never turned back into a sendable draft.
    mutating func complete(rejecting original: String? = nil) {
        guard saving else { return }
        saving = false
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

    init(count: Int) {
        lowerBound = max(0, count - Self.batch)
    }

    mutating func showEarlier() {
        lowerBound = max(0, lowerBound - Self.batch)
        following = false
    }

    mutating func setAtEnd(_ atEnd: Bool) {
        following = atEnd
    }

    mutating func jumpToLatest(count: Int) {
        self = Self(count: count)
    }

    func rows<Row>(in matches: [Row]) -> ArraySlice<Row> {
        matches.dropFirst(lowerBound)
    }

    static func matches<Row>(_ rows: [Row], query: String, text: KeyPath<Row, String>) -> [Row] {
        guard !query.isEmpty else { return rows }
        return rows.filter { $0[keyPath: text].localizedStandardContains(query) }
    }
}
