import Foundation

/// Selection only. The caller receives all items in picker order or none.
/// A batch never queues messages and never exposes a partially decoded list.
struct XauAttachmentBatch {
    static let maxItems = 10
    static let maxBytes = 24 * 1024 * 1024

    let expected: Int
    private var prepared: [XauPickedAttachment] = []
    private var bytes = 0
    private var total = 0
    private var failed = false

    init?(count: Int) {
        guard (1...Self.maxItems).contains(count) else { return nil }
        expected = count
    }

    var count: Int { prepared.count }
    var result: [XauPickedAttachment]? { count == expected ? prepared : nil }

    mutating func append(_ item: XauPickedAttachment) -> Bool {
        let valid = item.largeDocument == nil
            ? (1...XauPickedAttachment.maxBytes).contains(item.data.count)
            : ConversationAttachment.validLargeDocument(item, caption: "")
        guard !failed, count < expected, valid,
              item.byteCount <= XauPickedAttachment.maxDocumentBytes - total,
              item.data.count <= Self.maxBytes - bytes else {
            prepared.removeAll()
            failed = true
            return false
        }
        total += item.byteCount
        bytes += item.data.count
        prepared.append(item)
        return true
    }

    static func accepts(_ files: [XauPickedAttachment]) -> Bool {
        guard var batch = Self(count: files.count) else { return false }
        return files.allSatisfy { batch.append($0) }
    }
}
