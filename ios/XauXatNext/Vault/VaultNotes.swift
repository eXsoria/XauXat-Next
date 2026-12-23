import Foundation

enum PersonalVault {
    // The 370 configuration includes Plus. Losing access to new vaults
    // never prevents opening or managing one that was already created.
    enum Plan {
        case free, plus
        static let current = Plan.plus
        func canCreate(existing: Int) -> Bool { existing == 0 || self == .plus }
    }

    enum Failure: Error, Equatable {
        case stale, unavailable, invalid, samePIN, rejected(PINStatus)

        var message: String {
            switch self {
            case .unavailable: return "Não foi possível abrir ou guardar o cofre."
            case .stale: return "O cofre mudou. Fecha e volta a abrir."
            case .invalid: return "Verifica o conteúdo e volta a tentar."
            case .samePIN: return "Escolhe um PIN diferente do atual e do PIN da aplicação."
            case .rejected(let status): return status.message ?? "PIN incorreto."
            }
        }
    }

    enum Lock: String, Codable, Sendable { case app, separate }
    enum Tint: String, Codable, CaseIterable, Sendable { case blue, green, orange, purple, pink, teal }

    struct Header: Codable, Equatable, Identifiable, Sendable {
        let id: UUID
        var version = UUID()
        var title: String
        var tint: Tint?
        var method: Lock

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
    }

    struct Note: Codable, Equatable, Identifiable, Sendable {
        let id: UUID
        let date: Date
        var text: String
        var edited = false

        static func accepts(_ value: String) -> Bool {
            value.utf8.count <= 65_536 && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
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

        func matches(owner: UUID, id: UUID) -> Bool {
            owner == self.owner && vault == id &&
                Set(notes.map(\.id)).count == notes.count &&
                notes.allSatisfy { Note.accepts($0.text) && $0.date.timeIntervalSince1970.isFinite }
        }

        mutating func apply(_ change: Mutation) throws {
            switch change {
            case let .save(expected, text):
                guard Note.accepts(text) else { throw Failure.invalid }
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
            }
            version = UUID()
        }
    }
}
