import Foundation

/// One URL delivered by the OS, in memory only. An invitation received
/// during startup waits for unlock. A URL sent to an open account cannot
/// cross to a different account. Consuming it only opens the consent UI.
struct InvitationInbox {
    private struct Entry {
        let id = UUID()
        let text: String
        let owner: UUID?
        let time: TimeInterval
    }

    private var pending: Entry?
    private var last: (owner: UUID, digest: Int, time: TimeInterval)?
    var pendingID: UUID? { pending?.id }

    mutating func receive(_ text: String, owner: UUID?,
                          now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard text.utf8.count <= 16_384, text.hasPrefix("simplex:/"),
              !text.hasPrefix("simplex://"), text.utf8.allSatisfy({ (33...126).contains($0) })
        else { return }
        enqueue(text, owner: owner, now: now)
    }

    mutating func receiveFromChat(_ text: String, owner: UUID,
                                  now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard case .invitation = MessageLinks.target(text) else { return }
        enqueue(text, owner: owner, now: now)
    }

    private mutating func enqueue(_ text: String, owner: UUID?, now: TimeInterval) {
        if let pending, now >= pending.time, now - pending.time < 300,
           pending.owner == nil || pending.owner == owner { return }
        if let last, last.owner == owner, now >= last.time, now - last.time < 5,
           text.hashValue == last.digest { return }
        pending = Entry(text: text, owner: owner, time: now)
    }

    mutating func take(_ id: UUID, for owner: UUID,
                       now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> String? {
        guard let entry = pending, entry.id == id else { return nil }
        pending = nil
        guard entry.owner == nil || entry.owner == owner,
              now >= entry.time, now - entry.time < 300 else { return nil }
        last = (owner, entry.text.hashValue, now)
        return entry.text
    }
}
