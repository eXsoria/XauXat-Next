import CryptoKit
import Foundation

/// A pending confirmation retains no body or previous versions. Resolve the
/// exact text again inside the original session, including after a refresh.
struct ConversationErasure {
    typealias Row = XauHistory.Message
    let target: Row.RowID
    // A marked message has no text to compare. It uses a separate command
    // which the engine rejects unless it is still marked and no longer pending.
    private let fingerprint: Data?
    private let deadline: Date?

    init?(_ message: Row) {
        guard Self.allowed(message) else { return nil }
        target = message.rowID
        fingerprint = message.markedDeleted ? nil : Data(SHA256.hash(data: Data(message.text.utf8)))
        deadline = Self.markDeadline(message)
    }

    private static func allowed(_ message: Row) -> Bool {
        guard message.id.count == 16, !message.live, !message.editPending, !message.deletePending,
              !message.reactions.pending else { return false }
        if message.markedDeleted { return message.acceptedOriginal || message.state == .received }
        switch message.state {
        case .received, .queued, .rejected, .accepted, .delivered, .read: return true
        case .sending: return false
        case .uncertain: return message.disconnected
        }
    }

    private static func markDeadline(_ message: Row) -> Date? {
        guard message.attachment == nil, message.timed == nil, !message.disconnected,
              !message.markedDeleted, message.acceptedOriginal else { return nil }
        return message.editableUntil ?? message.createdAt?.addingTimeInterval(86_400)
    }

    func canMarkForEveryone(at now: Date = Date()) -> Bool {
        guard let deadline else { return false }
        let remaining = deadline.timeIntervalSince(now)
        return remaining > 0 && remaining <= 86_400
    }

    func command(in rows: [Row]) -> [String: String]? {
        guard let row = rows.first(where: { $0.rowID == target }), Self.allowed(row) else { return nil }
        guard let fingerprint else {
            guard row.markedDeleted else { return nil }
            return ["op": "erase_marked", "id": target.bytes.base64EncodedString(),
                    "direction": target.outgoing ? "sent" : "received"]
        }
        guard !row.markedDeleted, Data(SHA256.hash(data: Data(row.text.utf8))) == fingerprint else { return nil }
        return ["op": "erase", "id": target.bytes.base64EncodedString(),
                "direction": target.outgoing ? "sent" : "received", "expected": row.text]
    }

    func retract(in rows: [Row], fullDelete: Bool = false, at now: Date = Date()) -> [String: String]? {
        guard target.outgoing, canMarkForEveryone(at: now),
              let row = rows.first(where: { $0.rowID == target }),
              Self.markDeadline(row) == deadline, let expected = command(in: rows)?["expected"] else { return nil }
        var request = ["op": "retract", "id": target.bytes.base64EncodedString(), "expected": expected]
        if fullDelete { request["full_delete"] = "yes" }
        return request
    }

    enum Pending: Equatable {
        case local(Row.RowID)
        case mark(Row.RowID)

        func completed(in rows: [Row]) -> Bool {
            switch self {
            case .local(let target): return !rows.contains { $0.rowID == target }
            case .mark(let target): return !rows.contains { $0.rowID == target && !$0.markedDeleted }
            }
        }
    }
}
