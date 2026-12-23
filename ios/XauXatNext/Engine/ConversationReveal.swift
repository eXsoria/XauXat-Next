import Foundation

/// One visible bubble owns this state. Neither the conversation model nor a
/// snapshot, search result, export or draft ever owns a revealed string.
struct ConversationReveal {
    typealias ID = XauHistory.Message.RowID
    static let limit = 16_384
    private(set) var loading: UUID?
    private(set) var text: String?

    static func request(_ id: ID) -> [String: String] {
        ["op": "reveal", "id": id.bytes.base64EncodedString(), "direction": id.outgoing ? "sent" : "received"]
    }

    static func decode(_ bytes: Data, size: Int64) -> String? {
        guard size > 0, size <= Int64(limit), size <= Int64(bytes.count),
              let value = String(data: bytes.prefix(Int(size)), encoding: .utf8),
              !XauHistory.Message.protectedContent(value) else { return nil }
        return value
    }

    mutating func begin() -> UUID? {
        guard loading == nil, text == nil else { return nil }
        let token = UUID()
        loading = token
        return token
    }

    mutating func finish(_ token: UUID, value: String?) {
        guard loading == token else { return }
        loading = nil
        text = value
    }

    mutating func hide() {
        loading = nil
        text = nil
    }
}
