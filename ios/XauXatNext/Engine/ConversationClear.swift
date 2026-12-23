import Foundation

/// This request carries no text, PIN, or reusable proof of authorization.
/// The engine also checks its opaque selection under the checkpoint lock.
struct ConversationClear: Identifiable {
    enum Purpose: String { case history = "clear_history", chat = "delete_chat", contact = "delete_contact" }
    let purpose: Purpose
    let id = UUID()
    let scope: ConversationLock.Scope
    let session: UUID
    let bookmark: ObjectIdentifier
    let protection: ConversationLock.Stamp?
    let route: UUID?
    private let expected: String
    private let phase: PairedSnapshot.Phase

    init?(scope: ConversationLock.Scope, session: UUID, bookmark: ObjectIdentifier,
          protection: ConversationProtection, snapshot: PairedSnapshot, purpose: Purpose = .history) {
        let token: String
        switch purpose {
        case .history:
            guard !protection.locked || protection.route != nil,
                  snapshot.phase.hasHistory, let value = snapshot.clearToken else { return nil }
            token = value
        case .chat:
            guard !protection.locked, snapshot.phase == .active, !snapshot.chatDeleted,
                  let value = snapshot.deleteToken else { return nil }
            token = value
        case .contact:
            guard !protection.locked || protection.route != nil,
                  snapshot.phase.hasHistory, let value = snapshot.contactToken else { return nil }
            token = value
        }
        self.purpose = purpose
        self.scope = scope
        self.session = session
        self.bookmark = bookmark
        self.protection = protection.stamp
        self.route = protection.route
        expected = token
        phase = snapshot.phase
    }

    func command(matching current: Self?) -> [String: String]? {
        guard let current, purpose == current.purpose, scope == current.scope, session == current.session,
              bookmark == current.bookmark, protection == current.protection, route == current.route,
              phase == current.phase, expected == current.expected else { return nil }
        return ["op": purpose.rawValue, "expected": expected]
    }

    fileprivate func allowedInList(contacts: Bool, clearing: Bool) -> Bool {
        guard protection == nil, route == nil else { return false }
        if clearing { return purpose == .history && (!contacts || phase == .active) }
        if contacts { return phase == .active && purpose == .contact }
        return phase == .blocked ? purpose == .contact : purpose == .chat
    }

    static let changed = "A conversa mudou. Volta a verificar as mensagens antes de apagar."
    static let unavailable = "Não é possível limpar a conversa enquanto houver alterações por confirmar."
}

/// A selection contains neither message bodies nor a reusable PIN proof.
/// The order is the one shown at confirmation, even if a refresh sorts the list.
struct ConversationDeletion: Identifiable {
    let id = UUID()
    let owner: UUID
    let contacts: Bool
    let clearing: Bool
    private let targets: [(UUID, ConversationClear)]
    var count: Int { targets.count }
    var ids: Set<UUID> { Set(targets.map { $0.0 }) }

    init?(contacts: Bool, clearing: Bool = false, selected: [(UUID, ConversationClear?)]) {
        guard let owner = selected.first?.1?.scope.owner else { return nil }
        var ids = Set<UUID>()
        var accounts = Set<String>()
        var verified: [(UUID, ConversationClear)] = []
        for (id, request) in selected {
            guard let request, request.scope.owner == owner,
                  request.allowedInList(contacts: contacts, clearing: clearing),
                  ids.insert(id).inserted, accounts.insert(request.scope.account).inserted else { return nil }
            verified.append((id, request))
        }
        self.owner = owner
        self.contacts = contacts
        self.clearing = clearing
        targets = verified
    }

    /// Validate the whole set around the PIN prompt and again before each
    /// independent checkpoint. Never retry a stale request on a new identity.
    @MainActor
    func run(current: (UUID) -> ConversationClear?,
             verify: () async throws -> Void,
             completed: (UUID) -> Void = { _ in },
             apply: (UUID, ConversationClear) async -> String?) async throws -> String? {
        func valid() -> Bool {
            !Task.isCancelled && targets.allSatisfy { $0.1.command(matching: current($0.0)) != nil }
        }
        guard valid() else { return Self.changed }
        try await verify()
        guard valid() else { return Self.changed }
        for (index, target) in targets.enumerated() {
            func stopped(_ reason: String) -> String {
                index == 0 ? reason : "Eliminações concluídas: \(index) de \(count). \(reason)"
            }
            guard !Task.isCancelled, target.1.command(matching: current(target.0)) != nil else {
                return stopped(Self.changed)
            }
            if let error = await apply(target.0, target.1) { return stopped(error) }
            completed(target.0)
        }
        return nil
    }

    static let changed = "A seleção mudou. Verifica os itens antes de continuar."
}
