import Foundation

extension XauHistory.Message {
    var canReply: Bool {
        !live && (attachment?.available ?? true) && timed == nil && (state == .received || acceptedOriginal)
            && !markedDeleted && !editPending && !Self.protectedContent(text)
    }

    static func creationTime(_ seconds: UInt64?) -> Date? {
        guard let seconds, (1...253_402_300_799).contains(seconds) else { return nil }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }
}

/// Only resolve against the already decoded part of this same snapshot.
/// The wire reference never supplies display text or a trusted author name.
struct ConversationQuote: Sendable {
    typealias Row = XauHistory.Message
    struct Reference: Decodable {
        let id: String
        let outgoing: Bool
        let version: Int?
    }

    let target: Row.RowID?
    let displayText: String

    init(_ reference: Reference, earlier: [Row.RowID: Row]) {
        guard let bytes = Data(base64Encoded: reference.id), bytes.count == 16,
              let version = reference.version, (0...16).contains(version),
              let row = earlier[Row.RowID(outgoing: reference.outgoing, bytes: bytes)],
              !row.markedDeleted, row.attachment?.available ?? true, row.timed == nil,
              version <= row.previous.count, row.attachment == nil || version == 0 else {
            target = nil
            displayText = "Mensagem indisponível"
            return
        }
        if version == 0 || Row.protectedContent(row.text) {
            displayText = row.displayText
            target = Row.protectedContent(row.text) ? nil : row.rowID
        } else {
            displayText = row.displayText(forVersionAt: version - 1)
            target = Row.protectedContent(row.previous[version - 1]) ? nil : row.rowID
        }
    }
}

extension ConversationBookmark {
    func openQuote(from source: Row.RowID, target: Row.RowID, in rows: [Row]) -> Bool {
        guard let index = rows.firstIndex(where: { $0.rowID == source }),
              !rows[index].markedDeleted, rows[index].timed == nil, rows[index].quote?.target == target,
              rows[..<index].contains(where: { $0.rowID == target && !$0.markedDeleted && $0.timed == nil }) else { return false }
        record(target, atEnd: false, covered: false)
        return true
    }
}

/// A selection belongs to one unlocked composer. Its typed text remains in
/// the normal draft. Neither the target nor its body is written to that draft.
struct ConversationContext {
    typealias Row = XauHistory.Message
    struct Reply {
        let session = UUID()
        let target: Row.RowID
        let expected: String

        func valid(in rows: [Row]) -> Bool {
            guard let current = rows.first(where: { $0.rowID == target }) else { return false }
            return current.canReply && current.text.utf8.elementsEqual(expected.utf8)
        }

        /// A file may quote ordinary text. Replying to a file uses text.
        func attachmentReference(in rows: [Row]) -> [String: String]? {
            guard target.bytes.count == 16,
                  let row = rows.first(where: { $0.rowID == target }), row.attachment == nil,
                  row.canReply, row.text.utf8.elementsEqual(expected.utf8) else { return nil }
            return ["id": target.bytes.base64EncodedString(),
                    "direction": target.outgoing ? "sent" : "received", "expected": expected]
        }
    }

    private(set) var reply: Reply?
    var edit: ConversationEdit? {
        didSet {
            // Cancelling or saving the edit must not revive an invisible reply.
            if edit != nil { reply = nil }
        }
    }

    mutating func select(_ row: Row) -> Bool {
        guard edit == nil, row.canReply else { return false }
        reply = Reply(target: row.rowID, expected: row.text)
        return true
    }

    mutating func cancel(_ session: UUID) {
        if reply?.session == session { reply = nil }
    }

    // Drop references to erased messages, keeping the separate draft intact.
    mutating func reconcile(in rows: [Row]) {
        if let reply, !rows.contains(where: {
            $0.rowID == reply.target && !$0.markedDeleted && $0.timed == nil && ($0.attachment?.available ?? true)
        }) { self.reply = nil }
        if let edit, !rows.contains(where: { $0.rowID == edit.target && !$0.markedDeleted && $0.timed == nil }) { self.edit = nil }
    }

    func command(text: String, session: UUID?, rows: [Row]) -> [String: String]? {
        guard edit == nil, reply?.session == session else { return nil }
        guard let reply else { return ["op": "enqueue", "text": text] }
        guard reply.valid(in: rows) else { return nil }
        return [
            "op": "reply", "text": text, "id": reply.target.bytes.base64EncodedString(),
            "direction": reply.target.outgoing ? "sent" : "received", "expected": reply.expected
        ]
    }
}

// XauXat 0.0.1 ChatView, horizontal movement towards the other participant.
enum ReplySwipe {
    static func offset(_ drag: CGSize, outgoing: Bool) -> CGFloat {
        let sign: CGFloat = outgoing ? -1 : 1
        let distance = drag.width * sign
        guard distance > abs(drag.height) * 1.3 else { return 0 }
        return min(distance * 0.72, 56) * sign
    }

    static func activates(_ drag: CGSize, outgoing: Bool) -> Bool {
        abs(offset(drag, outgoing: outgoing)) >= 42
    }
}
