import Foundation

struct DemoMessage: Identifiable {
    let id = UUID()
    var text: String
    let outgoing: Bool
    let time: String
    var quotedID: UUID?
    var previousTexts: [String] = []
    var reactions: [String] = []
    var forwarded = false
    var mentionedIDs: [String] = []
    var previewHost: String?
    var protectedContent = false

    static let emoji = ["👍", "👎", "😀", "😂", "😢", "❤️", "🚀", "✅"]
    var previewText: String { protectedContent ? "Conteúdo protegido" : text }
    var editable: Bool { outgoing && !forwarded && !protectedContent }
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
    var draftMentions: [String: String] = [:]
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

// Local equivalents of the text actions in XauXat 141caa446, ChatView and ComposeView.
// Validate the current thread at confirmation, including after a sheet was presented.
extension DemoInbox {
    func mentionCandidates(for source: String) -> [DemoThread] {
        guard threads.contains(where: { $0.id == source && $0.isGroup }) else { return [] }
        return threads.filter { $0.kind == .direct && !$0.isBlocked && !$0.isLocked && !$0.isArchived }
    }

    @discardableResult
    mutating func commitText(_ text: String, to id: String, editing: UUID? = nil,
                             quoting: UUID? = nil, mentions: [String] = [], preview: String? = nil) -> Bool {
        guard !text.allSatisfy(\.isWhitespace), let i = threads.firstIndex(where: { $0.id == id }),
              threads[i].canSend, !threads[i].isBlocked else { return false }
        let valid = mentionCandidates(for: id).map(\.id)
        guard mentions.allSatisfy(valid.contains) else { return false }
        if let editing {
            guard quoting == nil, let j = threads[i].messages.firstIndex(where: { $0.id == editing }),
                  threads[i].messages[j].editable else { return false }
            var message = threads[i].messages[j]
            if text != message.text { message.previousTexts.append(message.text) }
            message.text = text
            message.mentionedIDs = mentions
            message.previewHost = preview
            threads[i].messages[j] = message
        } else {
            if let quoting {
                guard !threads[i].isVault,
                      threads[i].messages.contains(where: { $0.id == quoting && !$0.protectedContent }) else { return false }
            }
            let time = Date().formatted(date: .omitted, time: .shortened)
            threads[i].messages.append(DemoMessage(text: text, outgoing: true, time: time,
                                                  quotedID: quoting, mentionedIDs: mentions, previewHost: preview))
            threads[i].cleared = false
            threads[i].draft = ""
            threads[i].draftMentions.removeAll()
        }
        return true
    }

    mutating func react(_ emoji: String, to messageID: UUID, in threadID: String) {
        guard DemoMessage.emoji.contains(emoji), let i = threads.firstIndex(where: { $0.id == threadID }),
              !threads[i].isVault, !threads[i].isBlocked,
              let j = threads[i].messages.firstIndex(where: { $0.id == messageID && !$0.protectedContent }) else { return }
        var reactions = threads[i].messages[j].reactions
        if let index = reactions.firstIndex(of: emoji) {
            reactions.remove(at: index)
        } else if reactions.count < 3 {
            reactions.append(emoji)
        }
        threads[i].messages[j].reactions = reactions
    }

    func forwardTargets(from source: String) -> [DemoThread] {
        threads.filter {
            $0.id != source && $0.canSend && !$0.isBlocked && !$0.isLocked && !$0.isArchived && !$0.isVault
        }
    }

    @discardableResult
    mutating func forward(_ ids: Set<UUID>, from source: String, to target: String) -> Bool {
        guard !ids.isEmpty, let origin = threads.first(where: { $0.id == source }),
              !origin.isVault, !origin.isLocked, !origin.isArchived,
              forwardTargets(from: source).contains(where: { $0.id == target }),
              let destination = threads.firstIndex(where: { $0.id == target }) else { return false }
        let items = origin.messages.filter { ids.contains($0.id) && !$0.protectedContent }
        guard items.count == ids.count else { return false }
        let time = Date().formatted(date: .omitted, time: .shortened)
        threads[destination].cleared = false
        threads[destination].messages += items.map {
            DemoMessage(text: $0.text, outgoing: true, time: time, forwarded: true)
        }
        return true
    }

    mutating func removeMessages(_ ids: Set<UUID>, in source: String) {
        guard let i = threads.firstIndex(where: { $0.id == source }) else { return }
        threads[i].messages.removeAll { ids.contains($0.id) }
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
                threads[index].draftMentions.removeAll()
                threads[index].unread = 0
                threads[index].cleared = threads[index].kind == .direct
            }
        }
    }
}
