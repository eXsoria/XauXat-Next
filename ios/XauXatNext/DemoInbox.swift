import Foundation

struct DemoMessage: Identifiable {
    let id = UUID()
    var text: String
    let outgoing: Bool
    let time: String
}

// Shared-vault membership and file placeholders belong to one in-memory profile.
// XauXat 141caa446 (368), adapted 2026-12-21. See Vault.md and LICENSE.reference.
struct DemoVault {
    enum Membership { case local, owner, member }
    struct File: Identifiable {
        let id = UUID()
        let name: String
        var opened = false
    }

    var tint: String?
    var membership: Membership = .local
    var members: [String] = []
    var fileAlerts = false
    var files: [File] = []
    var freePreview = false
    var shared: Bool { membership != .local }

    func allowsFiles(existingMedia: Int, adding: Int) -> Bool {
        guard adding > 0 else { return true }
        return !freePreview || shared || existingMedia + files.count + adding <= 5
    }
}

// A cancelled sheet drops this value. No message is touched until the last
// challenge has succeeded and the complete selection has been checked again.
struct VaultDeletion {
    let ids: Set<String>
    private var remaining: ArraySlice<String>
    var next: String? { remaining.first }

    init?(_ ordered: [String], in inbox: DemoInbox) {
        ids = Set(ordered)
        remaining = ordered[...]
        guard ordered.count == ids.count, valid(in: inbox) else { return nil }
    }

    func valid(in inbox: DemoInbox) -> Bool {
        !ids.isEmpty && ids.allSatisfy { id in
            inbox.access.has(.thread(id)) &&
                inbox.threads.contains { $0.id == id && $0.isVault && !$0.vault.shared }
        }
    }

    func verified(_ id: String) -> Self? {
        guard id == next else { return nil }
        var copy = self
        copy.remaining = remaining.dropFirst()
        return copy
    }

    func commit(to inbox: inout DemoInbox) -> Bool {
        guard remaining.isEmpty, valid(in: inbox) else { return false }
        var updated = inbox
        updated.delete(ids: ids, removeContacts: false)
        for i in updated.threads.indices where ids.contains(updated.threads[i].id) {
            updated.threads[i].vault.files = []
        }
        inbox = updated
        return true
    }
}

extension DemoInbox {
    mutating func createVault(_ thread: DemoThread, staged: DemoAccess) -> Bool {
        guard thread.isVault, !thread.name.isEmpty, !threads.contains(where: { $0.id == thread.id }),
              thread.vault.membership != .member || vaultInvitationPending else { return false }
        var updated = self
        guard updated.access.commitNewVaultPIN(thread.id, from: staged) else { return false }
        if thread.vault.membership == .member { updated.vaultInvitationPending = false }
        updated.threads.append(thread)
        self = updated
        return true
    }
}

struct DemoThread: Identifiable {
    enum Kind { case direct, group, vault }

    let id: String
    var name: String
    let kind: Kind
    var bio: String
    var vault = DemoVault()
    var unread: Int
    var messages: [DemoMessage]
    var isLocked = false
    var cleared = false
    var isArchived = false
    var isFavorite = false
    var isMuted = false
    var isBlocked = false
    var canSend = true
    var draft = ""
    var wallpaper = "default"

    var isGroup: Bool { kind == .group }
    var isVault: Bool { kind == .vault }
}

// Only synthetic, in-memory presentation data. No delivery state, storage or transport.
struct DemoInbox {
    var access = DemoAccess()
    var vaultInvitationPending = true
    var threads = [
        DemoThread(id: "ines", name: "Inês Lopes", kind: .direct, bio: "Sempre a caminho.", unread: 1, messages: [
            DemoMessage(text: "Ainda vamos à praia ao fim da tarde?", outgoing: true, time: "15:31"),
            DemoMessage(text: "Sim! Encontramo-nos junto ao farol.", outgoing: false, time: "15:42")
        ]),
        DemoThread(id: "tiago", name: "Tiago Silva", kind: .direct, bio: "Porto", unread: 0, messages: [
            DemoMessage(text: "Café amanhã?", outgoing: false, time: "12:02"),
            DemoMessage(text: "Combinado, às dez.", outgoing: true, time: "12:04")
        ]),
        DemoThread(id: "rita", name: "Rita Costa", kind: .direct, bio: "Fotografia e viagens", unread: 0, messages: [
            DemoMessage(text: "Adorei as fotografias de ontem!", outgoing: false, time: "09:28")
        ]),
        DemoThread(id: "trilhos", name: "Trilhos de domingo", kind: .group, bio: "", unread: 1, messages: [
            DemoMessage(text: "Levo o mapa do percurso.", outgoing: false, time: "14:30")
        ]),
        DemoThread(id: "notas", name: "O meu cofre", kind: .vault, bio: "", unread: 0, messages: [
            DemoMessage(text: "Lista para domingo\nÁgua, fruta e casaco.", outgoing: true, time: "08:45")
        ])
    ]

    func matching(_ kind: DemoThread.Kind, search: String) -> [DemoThread] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return threads.filter {
            !$0.isArchived && $0.kind == kind && (term.isEmpty || $0.name.localizedStandardContains(term))
        }
    }

    func unread(_ kind: DemoThread.Kind) -> Int {
        threads.filter { $0.kind == kind && !$0.isLocked && !$0.isArchived && !$0.isMuted }.reduce(0) { $0 + $1.unread }
    }

    mutating func markRead(_ id: String) {
        guard let index = threads.firstIndex(where: { $0.id == id }) else { return }
        threads[index].unread = 0
    }

    mutating func append(_ text: String, to id: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let index = threads.firstIndex(where: { $0.id == id }) else { return }
        guard threads[index].canSend, !threads[index].isBlocked else { return }
        let time = Date().formatted(date: .omitted, time: .shortened)
        threads[index].cleared = false
        threads[index].messages.append(DemoMessage(text: text, outgoing: true, time: time))
    }
}

extension DemoInbox {
    mutating func delete(ids: Set<String>, removeContacts: Bool) {
        guard ids.isSubset(of: Set(threads.map(\.id))) else { return }
        if removeContacts {
            for id in ids { access.remove(.thread(id)) }
            threads.removeAll { ids.contains($0.id) && $0.kind == .direct }
        } else {
            for index in threads.indices where ids.contains(threads[index].id) {
                threads[index].messages = []
                threads[index].draft = ""
                threads[index].unread = 0
                threads[index].cleared = threads[index].kind == .direct
            }
        }
    }
}
