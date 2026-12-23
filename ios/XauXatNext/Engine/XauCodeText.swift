import Foundation

/// A selection contains a destination and, for reading, exactly one encrypted
/// revision. An invalid or replaced envelope can never become a new draft.
struct XauCodeText<Destination, Row: Equatable>: Identifiable {
    let id = UUID()
    let owner: UUID
    let ticket: UUID
    let destination: Destination
    private(set) var source: Row?
    private(set) var envelope: XauCodeEnvelope?
    private var wire: String?

    init(owner: UUID, ticket: UUID, destination: Destination) {
        self.owner = owner
        self.ticket = ticket
        self.destination = destination
    }

    func opening(_ row: Row, text: String?) -> Self? {
        guard let text, let envelope = try? XauCodeEnvelope.fromWireText(text) else { return nil }
        var result = Self(owner: owner, ticket: ticket, destination: destination)
        result.source = row
        result.wire = text
        result.envelope = envelope
        return result
    }

    func matches(_ row: Row, text: String?) -> Bool {
        guard source == row, let text, let wire else { return false }
        return wire.utf8.elementsEqual(text.utf8)
    }
}

/// View state only. It never participates in draft recovery, replies or live
/// updates. The recipient checks their code with XauCodeAccess instead.
struct XauCodeForm {
    var text = ""
    var code = ""
    var confirmation = ""
    var limit: Int? = 5 {
        didSet { if limit == nil { destroy = false } }
    }
    var destroy = false

    func problem(media: Bool) -> String? {
        if !media && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "Escreve uma mensagem."
        }
        if code != confirmation { return "Os códigos não coincidem." }
        if !(4...128).contains(code.utf8.count) || (try? XauCodeEnvelope.normalized(code)) == nil {
            return "Usa um código com 4 a 128 bytes."
        }
        if let limit {
            guard XauCodeEnvelope.allowedAttemptLimits.contains(limit) else { return "Escolhe um limite de tentativas." }
        } else if destroy { return "Escolhe um limite de tentativas." }
        return nil
    }
}

typealias XauDirectCodeText = XauCodeText<ConversationBookmark, XauHistory.Message.RowID>
typealias XauGroupCodeText = XauCodeText<String, String>

extension XauHistory.Message {
    var codeText: String? {
        guard !markedDeleted, !live, timed == nil, attachment == nil, Self.protectedContent(text) else { return nil }
        return text
    }
}

extension GroupResponse.Row {
    var codeText: String? {
        guard !hidden, attachment == nil, XauHistory.Message.protectedContent(text) else { return nil }
        return text
    }
}
