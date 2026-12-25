import Foundation

/// What a VoIP push says: only the id of the call. No name, no conversation.
struct CallWake: Equatable, Sendable {
    static let field = "xauCall"
    let id: String

    init?(_ payload: [AnyHashable: Any]) {
        guard let fields = payload[Self.field] as? [AnyHashable: Any], fields.count == 1,
              let id = fields["id"] as? String, (1...64).contains(id.utf8.count),
              id.utf8.allSatisfy({ byte in
                  (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
                      || byte == 45 || byte == 95 || byte == 61
              }) else { return nil }
        self.id = id
    }

    init(id: String) { self.id = id }

    var payload: [String: Any] { [Self.field: ["id": id]] }
}
