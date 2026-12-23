import CryptoKit
import Foundation

/// A menu may stay open across an edit or a refresh. Keep a reference to
/// exactly what the user selected without storing plaintext in the menu.
struct ConversationExport {
    typealias Row = XauHistory.Message
    enum Part {
        case text
        case previous(Int)
        case quote
        case attachment
    }

    private let source: Row.RowID
    private let part: Part
    private let quoted: Row.RowID?
    private let fingerprint: Data

    init?(_ row: Row, part: Part = .text) {
        if case .attachment = part {
            guard let digest = Self.attachmentDigest(row) else { return nil }
            fingerprint = digest
        } else {
            guard let value = Self.value(in: row, part: part) else { return nil }
            fingerprint = Data(SHA256.hash(data: Data(value.utf8)))
        }
        source = row.rowID
        self.part = part
        if case .quote = part { quoted = row.quote?.target }
        else { quoted = nil }
    }

    private static func value(in row: Row, part: Part) -> String? {
        guard !row.live, row.attachment == nil, row.timed == nil, !row.markedDeleted,
              !Row.protectedContent(row.text) else { return nil }
        let value: String
        switch part {
        case .text: value = row.text
        case .previous(let index):
            guard row.previous.indices.contains(index) else { return nil }
            value = row.previous[index]
        case .quote:
            guard let quote = row.quote, quote.target != nil else { return nil }
            value = quote.displayText
        case .attachment: return nil
        }
        guard !value.isEmpty, !Row.protectedContent(value) else { return nil }
        return value
    }

    func text(in rows: [Row]) -> String? {
        guard let index = rows.firstIndex(where: { $0.rowID == source }),
              let value = Self.value(in: rows[index], part: part),
              Data(SHA256.hash(data: Data(value.utf8))) == fingerprint else { return nil }
        if let quoted {
            guard rows[index].quote?.target == quoted,
                  let target = rows[..<index].first(where: { $0.rowID == quoted }),
                  target.timed == nil, !target.markedDeleted, !Row.protectedContent(target.text),
                  target.text.utf8.elementsEqual(value.utf8) ||
                    target.previous.contains(where: { $0.utf8.elementsEqual(value.utf8) }) else { return nil }
        }
        return value
    }

    // Bind the menu to the exact caption and description without retaining
    // media in it. The description never enters a forwarding command.
    private struct AttachmentVersion: Encodable {
        let text: String
        let attachment: ConversationAttachment
    }

    private static func attachmentDigest(_ row: Row) -> Data? {
        guard let file = row.attachment, row.canReply, !row.disconnected, !row.deletePending, row.id.count == 16,
              file.available, file.prepared == nil, file.allow_save == nil, file.open_count == nil,
              !Row.protectedContent(file.name) else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let bytes = try? encoder.encode(AttachmentVersion(text: row.text, attachment: file)) else { return nil }
        return Data(SHA256.hash(data: bytes))
    }

    struct Forward: Sendable {
        let id: Row.RowID
        let expected: String
        let file: ConversationAttachment?

        var canDownload: Bool { file != nil && !id.outgoing }

        var command: [String: String] {
            ["op": file == nil ? "forward" : "forward_attachment",
             "id": id.bytes.base64EncodedString(), "direction": id.outgoing ? "sent" : "received",
             "expected": expected]
        }
    }

    // Resolve only the current body. Never use a quote, a previous version,
    // a draft or an attachment that changed after the user opened the menu.
    func resolveForward(in rows: [Row]) -> Forward? {
        guard let row = rows.first(where: { $0.rowID == source }),
              row.canReply, !row.disconnected else { return nil }
        switch part {
        case .text:
            guard let expected = text(in: rows) else { return nil }
            return Forward(id: source, expected: expected, file: nil)
        case .attachment:
            guard let file = row.attachment, Self.attachmentDigest(row) == fingerprint else { return nil }
            return Forward(id: source, expected: row.text, file: file)
        case .quote, .previous: return nil
        }
    }

    func forward(in rows: [Row]) -> [String: String]? {
        resolveForward(in: rows)?.command
    }
}
