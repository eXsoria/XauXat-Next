import Foundation

extension XauHistory.Message {
    // Older clients carry protected content inside a text envelope. Never
    // expose its wire data as an editable draft or in version history.
    static func protectedContent(_ text: String) -> Bool {
        text.hasPrefix("🔒 XauXat protected content. Update XauXat to unlock it.") &&
        (text.contains("xauxat-code-lock:v1:") || text.contains("xauxat-code-lock-file:v1:"))
    }

    private static func visibleText(_ text: String) -> String {
        protectedContent(text) ? "🔒 Conteúdo protegido" : text
    }

    static var deletedPlaceholder: String { "Mensagem eliminada" }

    var displayText: String {
        if markedDeleted { return Self.deletedPlaceholder }
        if let attachment, attachment.restricted, text == attachment.name {
            return attachment.single?.label ?? "Conteúdo protegido"
        }
        return timed == nil ? Self.visibleText(text) : ConversationTimed.placeholder
    }

    func displayText(forVersionAt index: Int) -> String {
        guard !markedDeleted else { return Self.deletedPlaceholder }
        guard timed == nil else { return ConversationTimed.placeholder }
        return Self.visibleText(previous[index])
    }

    var acceptedOriginal: Bool {
        state == .accepted || state == .delivered || state == .read
    }

    func canEdit(at now: Date = Date()) -> Bool {
        guard attachment == nil, timed == nil, acceptedOriginal, !live, !forwarded, !markedDeleted, !editPending, !reactions.pending,
              !Self.protectedContent(text), let editableUntil else { return false }
        let remaining = editableUntil.timeIntervalSince(now)
        return remaining > 0 && remaining <= 86_400
    }
}

/// Ephemeral for this unlocked contact. Never save an edit as a draft for a
/// new message. A cancelled edit restores the normal composer unchanged.
struct ConversationEdit {
    let session = UUID()
    let target: XauHistory.Message.RowID
    let original: String
    var text: String
    private(set) var saving = false

    init?(_ message: XauHistory.Message, now: Date = Date()) {
        guard message.canEdit(at: now) else { return nil }
        target = message.rowID
        original = message.text
        text = message.text
    }

    var canSubmit: Bool {
        !saving && !text.utf8.elementsEqual(original.utf8) &&
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    mutating func submit(in rows: [XauHistory.Message], now: Date = Date()) -> [String: String]? {
        guard canSubmit, text.utf8.count <= 13_380,
              let current = rows.first(where: { $0.rowID == target }),
              current.canEdit(at: now), current.text.utf8.elementsEqual(original.utf8) else { return nil }
        saving = true
        return ["op": "edit", "id": target.bytes.base64EncodedString(), "expected": original, "text": text]
    }

    mutating func failed() { saving = false }
}
