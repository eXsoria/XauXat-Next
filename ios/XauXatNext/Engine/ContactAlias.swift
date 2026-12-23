import Foundation

/// A device-local name. It never replaces the peer's profile or enters the
/// outgoing profile, chat draft, receipts, or message search index.
enum ContactAlias {
    enum Issue: Error, Equatable {
        case characters, size, changed, unavailable, closed

        var message: String? {
            switch self {
            case .characters: return "O nome contém caracteres não permitidos."
            case .size: return "O nome pode ocupar até 1 024 bytes em UTF-8."
            case .changed: return "O nome do contacto mudou. Confirma o nome antes de voltar a editar."
            case .unavailable: return "Não foi possível guardar o nome do contacto. Tenta novamente."
            case .closed: return nil
            }
        }
    }

    // Rust str::trim uses Unicode White_Space. Keep the remaining UTF-8
    // unchanged, including combining marks and emoji joined by U+200D.
    static func normalize(_ input: String) throws -> String {
        let scalars = input.unicodeScalars
        // Even a control at the boundary is invalid. Only the byte limit
        // applies after trimming, as in the direct engine's alias validator.
        for scalar in scalars {
            switch scalar.value {
            case 0...0x1F, 0x7F...0x9F, 0x61C, 0x200E...0x200F, 0x2028...0x202E, 0x2066...0x2069:
                throw Issue.characters
            default: continue
            }
        }
        guard let first = scalars.firstIndex(where: { !$0.properties.isWhitespace }),
              let last = scalars.lastIndex(where: { !$0.properties.isWhitespace }) else { return "" }
        let result = String(scalars[first...last])
        guard result.utf8.count <= 1024 else { throw Issue.size }
        return result
    }

    static func decode(_ value: String?, phase: PairedSnapshot.Phase) throws -> String? {
        guard let value else { return nil }
        guard phase.hasHistory, !value.isEmpty,
              let clean = try? normalize(value), clean.utf8.elementsEqual(value.utf8) else {
            throw PairedFailure.invalid
        }
        return value
    }

    struct Change {
        let id = UUID()
        let bookmark: ConversationBookmark
        fileprivate let expected: String
        fileprivate let alias: String

        func command(in snapshot: PairedSnapshot?, session: ConversationBookmark) -> [String: String]? {
            guard session === bookmark, let snapshot, snapshot.phase.hasHistory,
                  expected.utf8.elementsEqual((snapshot.localAlias ?? "").utf8) else { return nil }
            return ["op": "local_alias", "expected": expected, "alias": alias]
        }
    }

    /// Owned by the authorized conversation. Only the open contact sheet
    /// needs the draft. A pending ID and a generic error can outlive it.
    struct Editor {
        private var owner: ConversationBookmark?
        private var original: String?
        private var draft = ""
        private var pending: UUID?
        private(set) var issue: Issue?
        var saving: Bool { pending != nil }

        func text(in snapshot: PairedSnapshot, bookmark: ConversationBookmark) -> String {
            owner === bookmark && original != nil ? draft : snapshot.localAlias ?? ""
        }

        func warning(in bookmark: ConversationBookmark) -> String? {
            owner === bookmark ? issue?.message : nil
        }

        mutating func type(_ text: String, in snapshot: PairedSnapshot, bookmark: ConversationBookmark) {
            guard !saving, snapshot.phase.hasHistory else { return }
            if owner !== bookmark || original == nil {
                owner = bookmark
                original = snapshot.localAlias ?? ""
            }
            draft = text
            issue = nil
        }

        mutating func begin(in snapshot: PairedSnapshot, bookmark: ConversationBookmark) -> Change? {
            guard !saving, let original else { return nil }
            guard owner === bookmark else {
                self = Editor()
                return nil
            }
            guard snapshot.phase.hasHistory, original.utf8.elementsEqual((snapshot.localAlias ?? "").utf8) else {
                self = Editor()
                owner = bookmark
                issue = .changed
                return nil
            }
            do {
                let clean = try normalize(draft)
                guard !clean.utf8.elementsEqual(original.utf8) else {
                    self = Editor()
                    return nil
                }
                let change = Change(bookmark: bookmark, expected: original, alias: clean)
                pending = change.id
                issue = nil
                draft = clean
                return change
            } catch {
                issue = error as? Issue ?? .unavailable
                return nil
            }
        }

        /// A swipe can dismiss the sheet before the focus change arrives.
        /// Prepare at most one write and drop both names immediately. Keep
        /// the pending ID so a late failure still reaches the original chat.
        mutating func dismiss(in snapshot: PairedSnapshot?, bookmark: ConversationBookmark) -> Change? {
            guard owner === bookmark, let snapshot, snapshot.phase.hasHistory else {
                self = Editor()
                return nil
            }
            let change = issue == nil ? begin(in: snapshot, bookmark: bookmark) : nil
            original = nil
            draft = ""
            return change
        }

        mutating func finish(_ change: Change, failure: Issue?) {
            guard pending == change.id else { return }
            if failure == .unavailable {
                pending = nil
            } else {
                self = Editor()
            }
            if failure == .changed { owner = change.bookmark }
            issue = failure
        }
    }

    // A queued local write must not start after the authorizing view was
    // revoked. DispatchQueue blocks do not inherit Task cancellation.
    final class Permit: @unchecked Sendable {
        private let lock = NSLock()
        private var revoked = false

        func revoke() {
            lock.lock()
            defer { lock.unlock() }
            revoked = true
        }

        func check() throws {
            lock.lock()
            defer { lock.unlock() }
            if revoked { throw CancellationError() }
        }
    }
}

extension PairedSnapshot {
    /// XauXat 370 NamedChat.chatViewName. Profile details still use name.
    var contactName: String { localAlias ?? name }

    func matchesContactName(_ query: String, contacts: Bool) -> Bool {
        if query.isEmpty { return true }
        return contacts ? contactName.localizedLowercase.contains(query.localizedLowercase)
                        : contactName.localizedCaseInsensitiveContains(query)
    }
}
