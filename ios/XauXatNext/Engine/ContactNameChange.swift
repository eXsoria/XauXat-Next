import Foundation

/// Informational events never become messages. In particular, their IDs
/// cannot authorize a reply, edit, erasure, export, reaction, or read.
struct ContactNameChange: Sendable {
    let id: Data
    let fromName: String
    let toName: String
    let createdAt: Date?
    let afterRows: Int

    struct Wire: Decodable {
        let id: String
        let from_name: String
        let to_name: String
        let created_at: UInt64?
        let after_rows: Int
    }

    static func decode(_ source: [Wire]?, current: String, phase: PairedSnapshot.Phase,
                       rows: Int) throws -> [Self] {
        guard let source, !source.isEmpty else { return [] }
        guard phase.hasHistory, source.count <= 64 else { throw PairedFailure.invalid }
        var result: [Self] = []
        var seen = Set<Data>()
        var position = 0
        for event in source {
            // Swift String equality folds canonically equivalent names.
            // The authenticated history compares their exact UTF-8 bytes.
            guard event.id.utf8.count == 24, let id = Data(base64Encoded: event.id),
                  id.count == 16, id.base64EncodedString() == event.id, seen.insert(id).inserted,
                  (position...rows).contains(event.after_rows),
                  !event.from_name.utf8.elementsEqual(event.to_name.utf8),
                  result.last?.toName.utf8.elementsEqual(event.from_name.utf8) ?? true else {
                throw PairedFailure.invalid
            }
            position = event.after_rows
            result.append(Self(id: id,
                               fromName: try display(event.from_name, initial: result.isEmpty),
                               toName: try display(event.to_name, initial: false),
                               createdAt: XauHistory.Message.creationTime(event.created_at),
                               afterRows: position))
        }
        guard result.last?.toName.utf8.elementsEqual(current.utf8) == true else { throw PairedFailure.invalid }
        return result
    }

    private static func display(_ value: String, initial: Bool) throws -> String {
        let scalars = value.unicodeScalars
        guard !value.isEmpty, value.utf8.count <= 200, value.utf8.count <= 128 || scalars.count <= 50,
              scalars.first?.properties.isWhitespace == false,
              scalars.last?.properties.isWhitespace == false else { throw PairedFailure.invalid }
        var text = ""
        for scalar in scalars {
            switch scalar.value {
            case 0...0x1F, 0x7F...0x9F, 0x202A...0x202E, 0x2066...0x2069:
                throw PairedFailure.invalid
            case 0x061C, 0x200E, 0x200F, 0x2028, 0x2029:
                // Legacy invitation names could contain these scalars.
                // Keep the history available without rendering their effects.
                guard initial else { throw PairedFailure.invalid }
                text.append("\u{FFFD}")
            default:
                text.unicodeScalars.append(scalar)
            }
        }
        return text
    }
}

/// Presentation order is the order of the committed history. Timestamps
/// can be missing, identical, or out of order across the two devices.
enum ConversationEntry: Identifiable {
    typealias Row = XauHistory.Message
    enum ID: Hashable {
        case text(Row.RowID)
        case rename(Data)

        var rowID: Row.RowID? {
            if case let .text(id) = self { return id }
            return nil
        }

        /// A trailing page of notices alone cannot prove that the end of
        /// the actual messages was visible.
        func visibleTail(_ tail: ConversationReadMarker.Tail?, last: Row.RowID?,
                         end: CGFloat, height: CGFloat) -> ConversationReadMarker.Tail? {
            guard let rowID, rowID == last else { return nil }
            return tail?.visible(end: end, height: height)
        }
    }

    case text(Row)
    case rename(ContactNameChange)

    var message: Row? {
        if case let .text(row) = self { return row }
        return nil
    }

    var id: ID {
        switch self {
        case let .text(row): return .text(row.rowID)
        case let .rename(event): return .rename(event.id)
        }
    }

    // Keep the snapshot's arrays shared even as the composer redraws. Resolve
    // only visible entries, looking through at most 64 notice positions.
    struct History: RandomAccessCollection {
        let rows: [Row]
        let changes: [ContactNameChange]
        let startIndex = 0
        var endIndex: Int { rows.count + changes.count }

        subscript(position: Int) -> ConversationEntry {
            for index in changes.indices {
                let boundary = changes[index].afterRows + index
                if boundary > position { return .text(rows[position - index]) }
                if boundary == position { return .rename(changes[index]) }
            }
            return .text(rows[position - changes.count])
        }
    }

    static func ordered(_ rows: [Row], changes: [ContactNameChange], query: String = "") -> History {
        History(rows: ConversationWindow.matches(rows, query: query), changes: query.isEmpty ? changes : [])
    }
}
