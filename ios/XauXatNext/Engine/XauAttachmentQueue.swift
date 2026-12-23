import Foundation

/// Ephemeral state for a single confirmation sheet. Only a successful
/// upload removes an item from the head, even if cancellation raced it.
struct XauAttachmentQueue {
    struct Item: Identifiable {
        let id = UUID()
        let file: XauPickedAttachment
        var caption = ""
    }

    enum Phase { case editing, sending, uncertain }

    private(set) var pending: [Item]
    private(set) var committed = 0
    private(set) var phase: Phase = .editing
    private var selected: UUID?

    init(_ files: [XauPickedAttachment]) {
        pending = files.map { Item(file: $0) }
        // The original composer puts a single caption on the final item.
        selected = pending.last?.id
    }

    var total: Int { committed + pending.count }
    var current: Item? {
        phase == .editing ? pending.first { $0.id == selected } : pending.first
    }

    mutating func select(_ id: UUID) {
        guard phase == .editing, pending.contains(where: { $0.id == id }) else { return }
        selected = id
    }

    mutating func setCaption(_ text: String, for id: UUID) {
        guard phase == .editing, selected == id, let index = pending.firstIndex(where: { $0.id == id }) else { return }
        pending[index].caption = text
    }

    mutating func remove(_ id: UUID) {
        guard phase == .editing, selected == id, let index = pending.firstIndex(where: { $0.id == id }) else { return }
        pending.remove(at: index)
        selected = index < pending.count ? pending[index].id : pending.last?.id
    }

    mutating func begin() -> Bool {
        guard phase == .editing, !pending.isEmpty else { return false }
        phase = .sending
        return true
    }

    mutating func acknowledge(_ id: UUID) -> Bool {
        guard phase == .sending, pending.first?.id == id else { return false }
        pending.removeFirst()
        committed += 1
        if selected == id { selected = pending.first?.id }
        return true
    }

    mutating func stop(uncertain: Bool) {
        guard phase == .sending else { return }
        phase = uncertain ? .uncertain : .editing
    }
}
