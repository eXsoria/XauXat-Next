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
    }

    private let source: Row.RowID
    private let part: Part
    private let quoted: Row.RowID?
    private let fingerprint: Data

    init?(_ row: Row, part: Part = .text) {
        guard let value = Self.value(in: row, part: part) else { return nil }
        source = row.rowID
        self.part = part
        if case .quote = part { quoted = row.quote?.target }
        else { quoted = nil }
        fingerprint = Data(SHA256.hash(data: Data(value.utf8)))
    }

    private static func value(in row: Row, part: Part) -> String? {
        guard row.timed == nil, !row.markedDeleted, !Row.protectedContent(row.text) else { return nil }
        let value: String
        switch part {
        case .text: value = row.text
        case .previous(let index):
            guard row.previous.indices.contains(index) else { return nil }
            value = row.previous[index]
        case .quote:
            guard let quote = row.quote, quote.target != nil else { return nil }
            value = quote.displayText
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
}
