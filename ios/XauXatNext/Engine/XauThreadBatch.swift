import Foundation

/// A one-shot confirmation for a single list and profile. No chat, content,
/// token that could authorize a different action, or PIN is retained here.
struct XauThreadBatch: Identifiable {
    enum Action: String {
        case archive = "Arquivar", clear = "Limpar", delete = "Apagar"
    }

    private struct ArchiveTarget {
        let id: UUID
        let bookmark: ObjectIdentifier
        let entry: ConversationArchive.Entry
    }

    private enum Request {
        case archive([ArchiveTarget])
        case remove(ConversationDeletion)
    }

    let id = UUID()
    let owner: UUID
    let contacts: Bool
    let action: Action
    let ids: Set<UUID>
    private let request: Request

    var explanation: String {
        switch action {
        case .archive:
            return "As conversas e os contactos ficam ocultos nas listas. Podes voltar a mostrá-los nas definições sem perder mensagens."
        case .clear:
            return "As mensagens, incluindo as que ainda não foram enviadas, e os avisos de mudança de nome serão apagados apenas neste dispositivo. Mantêm-se as conversas e os contactos."
        case .delete:
            return contacts
                ? "Os contactos selecionados, as conversas e os rascunhos serão apagados definitivamente deste dispositivo. Os contactos não serão avisados."
                : "O histórico e as mensagens por enviar serão apagados apenas neste dispositivo. Mantêm-se os contactos ativos. Os contactos bloqueados serão apagados com as suas mensagens e rascunhos."
        }
    }

    @MainActor
    init?(_ action: Action, contacts: Bool, selected: Set<UUID>, in visible: [PairedConversation],
          directory: XauConversations, profile: XauProfile) {
        let rows = visible.filter { selected.contains($0.subscriptionID) }
        guard !selected.isEmpty, let owner = profile.slotID, rows.count == selected.count,
              Set(rows.map(\.subscriptionID)) == selected else { return nil }
        switch action {
        case .archive:
            var targets = [ArchiveTarget]()
            for chat in rows {
                guard !chat.isConversationLocked, let entry = chat.archiveTarget,
                      directory.canArchive(chat, entry: entry, profile: profile) else { return nil }
                targets.append(ArchiveTarget(id: chat.subscriptionID, bookmark: ObjectIdentifier(chat.bookmark),
                                             entry: entry))
            }
            guard profile.archive.archiving(targets.map(\.entry)) != nil else { return nil }
            request = .archive(targets)
        case .clear, .delete:
            let clear = action == .clear
            let targets = rows.map { ($0.subscriptionID, $0.listRequest(contacts: contacts, clearing: clear)) }
            guard let removal = ConversationDeletion(contacts: contacts, clearing: clear, selected: targets),
                  removal.owner == owner else { return nil }
            request = .remove(removal)
        }
        self.owner = owner
        self.contacts = contacts
        self.action = action
        self.ids = selected
    }

    @MainActor
    func submit(_ pin: String, profile: XauProfile, directory: XauConversations,
                selected: () -> Set<UUID>?, visible: (UUID) -> PairedConversation?,
                completed: (UUID) -> Void) async throws -> String? {
        var remaining = ids
        func current(_ id: UUID) -> PairedConversation? {
            guard !Task.isCancelled, profile.slotID == owner, selected() == remaining,
                  remaining.contains(id), let chat = visible(id), chat.subscriptionID == id,
                  !chat.isConversationLocked else { return nil }
            return chat
        }
        switch request {
        case let .archive(targets):
            let result = await profile.authenticateArchive(pin: pin, hidingSelection: targets.map(\.entry)) {
                targets.allSatisfy { target in
                    guard let chat = current(target.id), ObjectIdentifier(chat.bookmark) == target.bookmark
                    else { return false }
                    return directory.canArchive(chat, entry: target.entry, profile: profile)
                }
            }
            switch result {
            case .archived: return nil
            case let .failure(message):
                if message == profile.pinStatus.message { throw ConversationLock.Issue.denied(profile.pinStatus) }
                return message
            case let .management(grant):
                profile.closeArchive(grant)
                return ConversationDeletion.changed
            }
        case let .remove(deletion):
            return try await PairedConversation.deleteSelection(deletion, pin: pin, profile: profile, completed: { id in
                remaining.remove(id)
                completed(id)
            }, visible: current)
        }
    }
}
