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
    var media: DemoMedia?


    static let emoji = ["👍", "👎", "😀", "😂", "😢", "❤️", "🚀", "✅"]
    var editable: Bool { outgoing && !forwarded && !protectedContent && media == nil }
    var previewText: String { protectedContent ? "Conteúdo protegido" : text }
}

struct DemoThread: Identifiable {
    enum Kind { case direct, group, vault }

    let id: String
    var name: String
    let kind: Kind
    var bio: String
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
    var expressions = DemoExpressions()
    var access = DemoAccess()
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
            DemoMessage(text: $0.text, outgoing: true, time: time, forwarded: true, media: $0.media)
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

// Demo media from the 368 UI. Nothing here is an encrypted envelope, upload or system file.
struct DemoAsset: Identifiable, Equatable {
    enum Kind { case photo, video, file, voice, sticker, sound }
    let id = UUID()
    let kind: Kind
    let label: String
    let symbol: String
    var duration = 0
    var mask = "Original"
    var personal = false

    static let gallery: [DemoAsset] = [
        .init(kind: .photo, label: "Praia", symbol: "sun.max.fill"),
        .init(kind: .photo, label: "Montanha", symbol: "triangle.fill"),
        .init(kind: .photo, label: "Ilha", symbol: "leaf.fill"),
        .init(kind: .photo, label: "Bosque", symbol: "cloud.sun.fill"),
        .init(kind: .photo, label: "Noite", symbol: "moon.stars.fill"),
        .init(kind: .photo, label: "Cidade", symbol: "building.2.fill")
    ]
}

struct DemoExpressions {
    var items: [DemoAsset] = ["👍", "😂", "❤️", "🎉", "👀", "🔥"].map {
        DemoAsset(kind: .sticker, label: $0, symbol: "")
    } + ["Pop", "Ta-da", "Boing"].map { DemoAsset(kind: .sound, label: $0, symbol: "waveform") }
    var favorites: Set<UUID> = []
    var recent: [UUID] = []

    mutating func record(_ item: DemoAsset) {
        recent.removeAll { $0 == item.id }
        recent.insert(item.id, at: 0)
    }
}

struct DemoCode {
    let value: String
    let limit: Int?
    let erase: Bool
}

struct DemoMedia {
    enum Policy: Equatable { case normal, once(save: Bool), hold }
    enum Status { case available, exhausted, removed, viewed }
    var asset: DemoAsset?
    var caption: String
    let policy: Policy
    var code: DemoCode?
    var failures = 0
    var status = Status.available
    var savedInDemo: DemoAsset?

    var restricted: Bool { code != nil || policy != .normal || status != .available }

    // A single-use photo is displayed immediately. Holding and playback
    // require a separate user action after the viewer has been presented.
    mutating func preview(_ input: String) -> DemoMedia? {
        guard check(input) else { return nil }
        let payload = self
        if case .once = policy, asset?.kind == .photo { discard(.viewed) }
        return payload
    }

    mutating func revealHeldPhoto() -> Bool {
        guard status == .available, policy == .hold, asset?.kind == .photo else { return false }
        discard(.viewed)
        return true
    }

    mutating func playAudio(start: (DemoAsset) -> Bool) -> Bool {
        guard status == .available, let item = asset,
              item.kind == .voice || item.kind == .sound, start(item) else { return false }
        if case .once = policy { discard(.viewed) }
        return true
    }

    mutating func check(_ input: String) -> Bool {
        guard status == .available else { return false }
        guard let code else { return true }
        if code.value == input { return true }
        failures += 1
        if let limit = code.limit, failures >= limit {
            if code.erase { discard(.removed) } else { status = .exhausted }
        }
        return false
    }

    mutating func discard(_ state: Status) {
        asset = nil
        caption = ""
        code = nil
        status = state
    }
}

extension DemoInbox {
    // All target and quote checks precede any mutation. A newer draft is never cleared.
    mutating func commitMedia(_ assets: [DemoAsset], to id: String, caption: String, quoting: UUID?,
                              protection: DemoMedia.Policy, code: DemoCode?, consumeDraft: Bool) -> Bool {
        guard let i = threads.firstIndex(where: { $0.id == id }),
              threads[i].canSend, !threads[i].isBlocked,
              !assets.isEmpty || (code != nil && !caption.allSatisfy(\.isWhitespace)),
              assets.count <= 1 || assets.allSatisfy({ $0.kind == .photo }) else { return false }
        if let code {
            guard !code.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  (4...128).contains(code.value.utf8.count),
                  code.limit.map({ [3, 5, 10].contains($0) }) ?? !code.erase,
                  quoting == nil, protection == .normal else { return false }
        }
        if protection != .normal {
            guard !assets.isEmpty, assets.allSatisfy({ $0.kind == .photo })
                  || (assets.count == 1 && assets.first?.kind == .voice && protection == .once(save: false)) else { return false }
        }
        if let quoting {
            guard !threads[i].isVault,
                  threads[i].messages.contains(where: { $0.id == quoting && !$0.protectedContent }) else { return false }
        }
        let time = Date().formatted(date: .omitted, time: .shortened)
        let count = max(1, assets.count)
        for index in 0..<count {
            let last = index == count - 1
            let asset: DemoAsset? = assets.isEmpty ? nil : assets[index]
            let media = DemoMedia(asset: asset, caption: last ? caption : "", policy: protection, code: code)
            let summary = media.restricted ? "Conteúdo protegido" : (media.caption.isEmpty ? asset?.label ?? "" : media.caption)
            threads[i].messages.append(DemoMessage(text: summary, outgoing: true, time: time,
                                                   quotedID: last ? quoting : nil,
                                                   protectedContent: media.restricted, media: media))
        }
        if consumeDraft && threads[i].draft == caption {
            threads[i].draft = ""
            threads[i].draftMentions = [:]
        }
        threads[i].cleared = false
        return true
    }
}
