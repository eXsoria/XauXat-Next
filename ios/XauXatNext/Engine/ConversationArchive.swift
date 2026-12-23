import Foundation

/// Stored inside the sealed profile. The slot is only a fallback while its
/// identity is unavailable. Reusing the slot must not hide a different chat.
struct ConversationArchive: Codable, Equatable, Sendable {
    struct Entry: Codable, Equatable, Identifiable, Sendable {
        let number: Int
        let id: String

        init(number: Int, identity: DirectIdentity) {
            self.number = number
            id = HistoryScope(environment: identity.environment, profile: identity.profile,
                              conversation: identity.conversation, paired: true).account
        }
    }

    private(set) var entries: [Entry] = []

    var valid: Bool {
        entries.count <= XauContactSlots.count &&
        Set(entries.map(\.number)).count == entries.count &&
        Set(entries.map(\.id)).count == entries.count &&
        entries.allSatisfy {
            (1...XauContactSlots.count).contains($0.number) &&
            $0.id.utf8.count == 64 && $0.id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        }
    }

    func hides(number: Int, identity: DirectIdentity?) -> Bool {
        guard !entries.isEmpty else { return false }
        guard let identity else { return entries.contains { $0.number == number } }
        let target = Entry(number: number, identity: identity)
        return entries.contains { $0.id == target.id }
    }

    func changing(_ entry: Entry, archived: Bool) -> Self? {
        if archived { return archiving([entry]) }
        var result = self
        guard let index = result.entries.firstIndex(of: entry) else { return nil }
        result.entries.remove(at: index)
        return result.valid ? result : nil
    }

    /// Validate the complete batch before the single sealed profile write.
    func archiving(_ selection: [Entry]) -> Self? {
        guard !selection.isEmpty else { return nil }
        var result = self
        result.entries.append(contentsOf: selection)
        return result.valid ? result : nil
    }
}
