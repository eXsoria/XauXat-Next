import CryptoKit
import Foundation

/// A pending confirmation retains no body or previous versions. Resolve the
/// exact text again inside the original session, including after a refresh.
struct ConversationErasure {
    typealias Row = XauHistory.Message
    let target: Row.RowID
    private let fingerprint: Data
    private let deadline: Date?

    init?(_ message: Row) {
        guard Self.allowed(message) else { return nil }
        target = message.rowID
        fingerprint = Data(SHA256.hash(data: Data(message.text.utf8)))
        deadline = message.acceptedOriginal ? message.editableUntil : nil
    }

    private static func allowed(_ message: Row) -> Bool {
        guard message.id.count == 16, !message.editPending, !message.reactions.pending else { return false }
        switch message.state {
        case .received, .queued, .rejected, .accepted, .delivered, .read: return true
        case .sending, .uncertain: return false
        }
    }

    func canMarkForEveryone(at now: Date = Date()) -> Bool {
        guard let deadline else { return false }
        let remaining = deadline.timeIntervalSince(now)
        return remaining > 0 && remaining <= 86_400
    }

    func command(in rows: [Row]) -> [String: String]? {
        guard let row = rows.first(where: { $0.rowID == target }), Self.allowed(row),
              Data(SHA256.hash(data: Data(row.text.utf8))) == fingerprint else { return nil }
        return ["op": "erase", "id": target.bytes.base64EncodedString(),
                "direction": target.outgoing ? "sent" : "received", "expected": row.text]
    }
}
