import Foundation

enum PersonalVault {
    // The 370 configuration includes Plus. Losing access to new vaults
    // never prevents opening or managing one that was already created.
    enum Plan {
        case free, plus
        static var current: Self { XauPlusAccess.current.hasAccess ? .plus : .free }
        func canCreate(existing: Int) -> Bool { existing == 0 || self == .plus }

        func checkAddition(primary: Bool, accountFiles: Int, file: Bool) throws {
            guard self == .free else { return }
            guard primary else { throw Failure.readOnly }
            if file && accountFiles >= XauPlusAccess.freeVaultFiles { throw Failure.quota }
        }
    }

    enum Failure: Error, Equatable {
        case stale, unavailable, invalid, samePIN, rejected(PINStatus), quota, readOnly

        var message: String {
            switch self {
            case .unavailable: return "Não foi possível abrir ou guardar o cofre."
            case .stale: return "O cofre mudou. Fecha e volta a abrir."
            case .invalid: return "Verifica o conteúdo e volta a tentar."
            case .samePIN: return "Escolhe um PIN diferente do atual e do PIN da aplicação."
            case .rejected(let status): return status.message ?? "PIN incorreto."
            case .quota: return "O plano Free permite guardar até 5 ficheiros nos cofres pessoais."
            case .readOnly: return "O plano Free permite adicionar conteúdo ao cofre principal."
            }
        }
    }

    enum Lock: String, Codable, Sendable { case app, separate }
    enum LockChange: Equatable, Sendable {
        case use(Lock)
        case renewPIN
        case individual(Bool)

        static func individual(in headers: [Header]) -> Bool {
            headers.count > 1 || headers.first?.individual == true
        }
    }

    enum Tint: String, Codable, CaseIterable, Sendable { case blue, green, orange, purple, pink, teal }

    struct Header: Codable, Equatable, Identifiable, Sendable {
        let id: UUID
        var version = UUID()
        var title: String
        var tint: Tint?
        var method: Lock
        // Older vaults have no explicit display preference. Multiple
        // vaults always have independent credentials, including after import.
        var individual: Bool?

        var valid: Bool {
            !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                title.count <= 40 && title.utf8.count <= 512 &&
                title.rangeOfCharacter(from: .controlCharacters) == nil
        }

        mutating func rename(_ name: String, tint: Tint?) throws {
            var next = self
            next.title = name.trimmingCharacters(in: .whitespacesAndNewlines)
            next.tint = tint
            guard next.valid else { throw Failure.invalid }
            next.version = UUID()
            self = next
        }

        func changing(_ change: LockChange, among headers: [Header]) throws -> Self {
            guard headers.first(where: { $0.id == id }) == self else { throw Failure.stale }
            var next = self
            switch change {
            case .use(let target):
                guard target != method else { throw Failure.stale }
                next.method = target
            case .renewPIN:
                guard method == .separate else { throw Failure.stale }
            case .individual(let enabled):
                guard headers.count == 1, LockChange.individual(in: headers) != enabled
                else { throw Failure.stale }
                next.individual = enabled
            }
            next.version = UUID()
            return next
        }
    }

    /// Only personal vault headers can be part of a bulk clear. Equal
    /// names are allowed. The identity and revision must match exactly.
    struct Selection: Identifiable, Sendable {
        let id = UUID()
        let owner: UUID
        let previous: [Header]
        let targets: [Header]

        init?(owner: UUID, headers: [Header], selected: Set<UUID>) {
            guard !selected.isEmpty, headers.allSatisfy(\.valid),
                  Set(headers.map(\.id)).count == headers.count else { return nil }
            let targets = headers.filter { selected.contains($0.id) }
            guard targets.count == selected.count else { return nil }
            self.owner = owner
            previous = headers
            self.targets = targets
        }

        func current(owner: UUID?, headers: [Header]?, selected: Set<UUID>?, completed: Int) -> Bool {
            guard owner == self.owner, headers == previous, targets.indices.contains(completed)
            else { return false }
            return selected == Set(targets.dropFirst(completed).map(\.id))
        }

        var warning: String {
            let names = targets.map { "«\($0.title)»" }.joined(separator: "\n")
            return "Todas as notas e os ficheiros destes cofres serão apagados definitivamente. Os cofres e os seus bloqueios mantêm-se. A limpeza começa depois de confirmares todos os PINs.\n\n" + names
        }
    }

    struct Note: Codable, Equatable, Identifiable, Sendable {
        let id: UUID
        let date: Date
        var text: String
        var edited = false
        var attachment: Attachment?

        static func accepts(_ value: String) -> Bool {
            value.utf8.count <= 65_536 && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    struct Attachment: Codable, Equatable, Sendable {
        let name: String
        let image: Bool
        let size: Int

        var valid: Bool {
            (1...8_388_608).contains(size) && name.utf8.count <= 255 &&
                !["", ".", ".."].contains(name.trimmingCharacters(in: .whitespacesAndNewlines)) &&
                !name.contains(where: { "/\\:".contains($0) }) && name.rangeOfCharacter(from: .controlCharacters) == nil
        }
    }

    enum Mutation: Sendable {
        case save(Note?, String), delete([Note])
    }

    struct Document: Codable, Equatable, Sendable {
        let owner: UUID
        let vault: UUID
        private(set) var version = UUID()
        private(set) var notes: [Note] = []
        // Optional for the original notes-only format. No keys in UI rows.
        private(set) var fileKeys: [String: Data]?

        func matches(owner: UUID, id: UUID) -> Bool {
            owner == self.owner && vault == id &&
                Set(notes.map(\.id)).count == notes.count &&
                (fileKeys?.count ?? 0) == notes.filter({ $0.attachment != nil }).count &&
                notes.allSatisfy { note in
                    guard note.date.timeIntervalSince1970.isFinite else { return false }
                    guard let file = note.attachment else { return Note.accepts(note.text) }
                    return file.valid && fileKeys?[note.id.uuidString]?.count == 32 &&
                        (note.text.isEmpty || Note.accepts(note.text))
                }
        }

        mutating func attach(_ file: Attachment, caption: String, key: Data) throws -> Note {
            guard file.valid, key.count == 32, caption.isEmpty || Note.accepts(caption) else { throw Failure.invalid }
            let note = Note(id: UUID(), date: Date(), text: caption, attachment: file)
            if fileKeys == nil { fileKeys = [:] }
            fileKeys?[note.id.uuidString] = key
            notes.append(note)
            version = UUID()
            return note
        }

        func key(for note: Note) throws -> Data {
            guard note.attachment != nil, notes.contains(note), let key = fileKeys?[note.id.uuidString],
                  key.count == 32 else { throw Failure.stale }
            return key
        }

        mutating func apply(_ change: Mutation) throws {
            switch change {
            case let .save(expected, text):
                guard Note.accepts(text) || (text.isEmpty && expected?.attachment != nil) else { throw Failure.invalid }
                if let expected {
                    guard let index = notes.firstIndex(of: expected) else { throw Failure.stale }
                    notes[index].text = text
                    notes[index].edited = true
                } else {
                    notes.append(Note(id: UUID(), date: Date(), text: text))
                }
            case let .delete(targets):
                let ids = Set(targets.map(\.id))
                guard !ids.isEmpty, ids.count == targets.count,
                      notes.filter({ ids.contains($0.id) }) == targets else { throw Failure.stale }
                notes.removeAll { ids.contains($0.id) }
                for id in ids { fileKeys?[id.uuidString] = nil }
                if fileKeys?.isEmpty == true { fileKeys = nil }
            }
            version = UUID()
        }
    }
}
