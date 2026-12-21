// The share extension operates on declared metadata only, never on a user file.
enum ShareKind: String {
    case text = "Texto", link = "Ligação", image = "Fotografia", movie = "Vídeo", file = "Ficheiro"
    case invalid = "Partilha indisponível"

    static func classify(_ items: [[ShareKind]]) -> ShareKind {
        guard items.count == 1, let types = items.first else { return .invalid }
        return [.image, .movie, .file, .link, .text].first(where: types.contains) ?? .invalid
    }
}

struct ShareSelection {
    static let vault = "Cofre principal"
    static let samples = ["Inês Lopes", "Tiago Silva", "Trilhos de domingo", vault]
    private(set) var selected: String?
    var comment = ""
    var search = ""

    mutating func toggle(_ name: String, kind: ShareKind) -> Bool {
        guard Self.samples.contains(name), name != Self.vault, kind != .invalid else {
            selected = nil
            return false
        }
        selected = selected == name ? nil : name
        return true
    }

    mutating func clear() { self = ShareSelection() }
}
