import Foundation

/// This request carries no text, PIN, or reusable proof of authorization.
/// The engine also checks its opaque selection under the checkpoint lock.
struct ConversationClear: Identifiable {
    let id = UUID()
    let scope: ConversationLock.Scope
    let session: UUID
    let bookmark: ObjectIdentifier
    let protection: ConversationLock.Stamp?
    let route: UUID?
    private let expected: String
    private let phase: PairedSnapshot.Phase

    init?(scope: ConversationLock.Scope, session: UUID, bookmark: ObjectIdentifier,
          protection: ConversationProtection, snapshot: PairedSnapshot) {
        guard !protection.locked || protection.route != nil,
              snapshot.phase.hasHistory, let token = snapshot.clearToken else { return nil }
        self.scope = scope
        self.session = session
        self.bookmark = bookmark
        self.protection = protection.stamp
        self.route = protection.route
        expected = token
        phase = snapshot.phase
    }

    func command(matching current: Self?) -> [String: String]? {
        guard let current, scope == current.scope, session == current.session,
              bookmark == current.bookmark, protection == current.protection, route == current.route,
              phase == current.phase, expected == current.expected else { return nil }
        return ["op": "clear_history", "expected": expected]
    }

    static let changed = "A conversa mudou. Volta a verificar as mensagens antes de apagar."
    static let unavailable = "Não é possível limpar a conversa enquanto houver alterações por confirmar."
}
