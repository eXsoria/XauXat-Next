// Explicit live messages. Word boundaries follow XauXat 370 ComposeView.swift.
// The ordinary composer never schedules these commands.
import Foundation

struct ConversationLive {
    typealias Row = XauHistory.Message
    enum Action { case update, finish, cancel }

    // The local queue and a lock notification race at the first handoff.
    // Before it, the draft is still ours to recover. Afterwards only the
    // engine can establish whether a message was committed.
    final class Permit: @unchecked Sendable {
        private let lock = NSLock()
        private var revoked = false
        private var submitted = false

        func check() throws {
            lock.lock()
            defer { lock.unlock() }
            if revoked { throw CancellationError() }
        }

        func begin() throws {
            lock.lock()
            defer { lock.unlock() }
            if revoked { throw CancellationError() }
            submitted = true
        }

        func refused() {
            lock.lock()
            defer { lock.unlock() }
            submitted = false
        }

        @discardableResult
        func revoke() -> Bool {
            lock.lock()
            defer { lock.unlock() }
            revoked = true
            return submitted
        }
    }

    struct Offer: Identifiable {
        let id = UUID()
        let route: UUID
        let bookmark: ConversationBookmark
        let draft: String
        let resuming: Data?
        let initial: String

        init?(route: UUID, bookmark: ConversationBookmark, draft: String, rows: [Row]) {
            let active = rows.filter { $0.live && $0.state != .received }
            guard active.count <= 1 else { return nil }
            let original = active.first
            if let original {
                guard Self.safe(original) else { return nil }
            } else if !draft.isEmpty && !ConversationLive.valid(draft) { return nil }
            self.route = route
            self.bookmark = bookmark
            self.draft = draft
            resuming = original?.id
            initial = original?.text ?? draft
        }

        func matches(_ current: Self) -> Bool {
            route == current.route && bookmark === current.bookmark && resuming == current.resuming &&
            draft.utf8.elementsEqual(current.draft.utf8) && initial.utf8.elementsEqual(current.initial.utf8)
        }

        fileprivate static func safe(_ row: Row) -> Bool {
            row.live && row.id.count == 16 && row.state != .received && !row.markedDeleted &&
            !row.disconnected && row.attachment == nil && row.timed == nil && row.quote == nil && !row.forwarded &&
            !Row.protectedContent(row.text)
        }
    }

    let session: UUID
    let route: UUID
    let bookmark: ConversationBookmark
    let permit = Permit()
    // Only a new, explicit start transfers a draft to the live editor.
    // Resuming a previous message never takes the ordinary draft with it.
    private(set) var sourceDraft: String?
    private(set) var rowID: Data?
    private var expected: String?
    private var sampled: String
    var text: String
    var finalising = false
    var stopped = false

    init(_ offer: Offer) {
        session = offer.id
        route = offer.route
        bookmark = offer.bookmark
        sourceDraft = offer.resuming == nil ? offer.draft : nil
        rowID = offer.resuming
        expected = offer.resuming == nil ? nil : offer.initial
        text = offer.initial
        sampled = offer.initial
    }

    static func valid(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        text.utf8.count <= 13_380 && !Row.protectedContent(text)
    }

    // While typing, show the recipient complete words. After an unchanged
    // interval the current last word is also ready to send.
    mutating func command(_ action: Action, rows: [Row], fullDelete: Bool = false) throws -> [String: String]? {
        try permit.check()
        guard !finalising else { return nil }
        let active = rows.filter { $0.live && $0.state != .received }
        guard active.count <= 1, active.first?.id == rowID else { throw PairedFailure.refused }
        if let row = active.first {
            guard Offer.safe(row), let expected, row.text.utf8.elementsEqual(expected.utf8) else {
                throw PairedFailure.refused
            }
        }
        if action == .cancel {
            guard let rowID, let expected else { return nil }
            var request = ["op": "live_cancel", "id": rowID.base64EncodedString(), "expected": expected]
            if fullDelete { request["full_delete"] = "yes" }
            return request
        }
        guard !Row.protectedContent(text) else { throw PairedFailure.refused }
        var part = text
        if action == .update {
            if stopped { return nil }
            if !sampled.utf8.elementsEqual(text.utf8) {
                sampled = text
                if let end = text.lastIndex(where: { !$0.isLetter && !$0.isNumber }) {
                    part = String(text[...end])
                } else { return nil }
            }
            if let row = active.first, row.editPending || !row.acceptedOriginal { return nil }
            if let expected, expected.utf8.elementsEqual(part.utf8) { return nil }
            if part.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
        }
        guard Self.valid(part) else { throw PairedFailure.invalid }
        guard let rowID, let expected else {
            return ["op": action == .finish ? "enqueue" : "live_start", "text": part]
        }
        return ["op": action == .finish ? "live_finish" : "live_update",
                "id": rowID.base64EncodedString(), "expected": expected, "text": part]
    }

    // A successful submission is never retried as a second start, including
    // when a newer refresh superseded the read that followed the write.
    mutating func accept(_ sent: String, rows: [Row]) -> Bool {
        let active = rows.filter { $0.live && $0.state != .received }
        guard active.count == 1, let row = active.first, Offer.safe(row),
              (rowID == nil || row.id == rowID), row.text.utf8.elementsEqual(sent.utf8) else { return false }
        expected = sent
        rowID = row.id
        sourceDraft = nil
        return true
    }
}
