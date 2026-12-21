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
    var draftMentions: [String: String] = [:]
    var wallpaper = "default"

    var isGroup: Bool { kind == .group }
    var isVault: Bool { kind == .vault }
    var people = PeopleState()
}

// Demo-only presentation state. Reference: XauXat 141caa446, ChatInfoView,
// GroupPreferencesView, GroupLinkView, XauXatGroupAccessRules and ChatTypes.
enum PeopleRole: String, CaseIterable {
    case observer = "Observador", member = "Membro", moderator = "Moderador"
    case admin = "Administrador", owner = "Proprietário"
    var manages: Bool { self == .owner || self == .admin }
    var moderates: Bool { manages || self == .moderator }

    func title(channel: Bool) -> String {
        if channel && self == .observer { return "Subscritor" }
        if channel && self == .member { return "Colaborador" }
        return rawValue
    }
}

struct PeopleMember: Identifiable {
    let id: String
    let name: String
    var role: PeopleRole = .member
    var blocked = false
    var pending = false
    var support: [String] = []
}

struct PeopleOptions: Equatable {
    var voice = true
    var calls = true
    var reactions = true
    var fullDelete = false
    var membersCanSend = true
    var directMessages = false
    var membersCanInvite = false
    var expiry = "Desativada"
}

struct PeopleState {
    // Chat IDs can repeat when switching profiles or recreating a contact.
    let instance = UUID()
    var originalName: String?
    var alias = ""
    var receipts = "Predefinição"
    var retention = "Nunca"
    var options = PeopleOptions()
    var role: PeopleRole = .owner
    var members: [PeopleMember] = []
    var channel = false
    var left = false
    var incognito: String?
    var consumedInvite = false
    var switching = false
    var reports: [String] = []
    var support: [String] = []

    var available: Int { max(0, 100 - members.count - 1) } // Plus in build 368, including self
    var mayInvite: Bool { !left && (role.manages || (role != .observer && options.membersCanInvite)) }
    var mayPost: Bool { !left && (role.manages || (role != .observer && options.membersCanSend)) }
}

extension DemoThread {
    var canReact: Bool {
        !isVault && !isBlocked && !people.left && people.options.reactions
    }

    var canEditGroupProfile: Bool {
        isGroup && !isLocked && !isArchived && !people.left && people.role == .owner
    }

    var canEditPeopleOptions: Bool {
        kind == .direct ? !isBlocked && !isLocked && !isArchived : canEditGroupProfile
    }

    mutating func saveGroupProfile(_ proposed: String, welcome: String) -> Bool {
        let cleaned = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canEditGroupProfile, !cleaned.isEmpty, cleaned.count <= 64 else { return false }
        name = cleaned
        bio = welcome
        return true
    }

    mutating func savePeopleOptions(_ options: PeopleOptions) -> Bool {
        guard canEditPeopleOptions else { return false }
        people.options = options
        if isGroup { canSend = people.mayPost }
        return true
    }
}

struct ContactDeletion: Identifiable {
    enum Action { case clear, remove }
    let id = UUID()
    let action: Action
    let name: String
    fileprivate let owner: UUID
    fileprivate let target: String
    fileprivate let instance: UUID
    fileprivate let pinVersion: UUID
}

struct PeopleInvite: Identifiable {
    let id = UUID()
    var groupID: String?
    var incognito = false
    var limit = 1
    var expiry: Date?
    var code: String?
    var uses = 0
    var revoked = false

    var payload: String { "XAUXAT-DEMO-" + id.uuidString }
    var demoLink: String { DemoInviteLink.prefix + payload }

    func refusal(at now: Date) -> String? {
        if revoked { return "Convite revogado" }
        if let expiry, expiry <= now { return "Convite expirado" }
        if uses >= limit { return "Convite utilizado" }
        return nil
    }
}

// R048. Only locally generated invite identifiers can enter the demo.
// Route state never stores arbitrary URL text or the optional access code.
struct DemoInviteLink: Identifiable {
    static let prefix = "xauxat-next-demo://invite/"
    let id = UUID()
    let inviteID: UUID
    let profile: UUID
    let alternate: Bool
    private(set) var result: String?

    mutating func accept(in inbox: inout DemoInbox, code: String, profile: UUID, alternate: Bool, locked: Bool) {
        guard result == nil, let invite = invitation(in: inbox, profile: profile, alternate: alternate, locked: locked) else { return }
        result = inbox.acceptAccess(invite.id, code: code) ?? "Pedido aceite nesta sessão."
    }

    init?(_ url: URL, profile: UUID, alternate: Bool) {
        let marker = Self.prefix + "XAUXAT-DEMO-"
        let text = url.absoluteString
        guard text.utf8.count == marker.utf8.count + 36, text.hasPrefix(marker),
              let target = UUID(uuidString: String(text.suffix(36))),
              text == marker + target.uuidString else { return nil }
        inviteID = target
        self.profile = profile
        self.alternate = alternate
    }

    func matches(profile: UUID, alternate: Bool, locked: Bool) -> Bool {
        !locked && self.profile == profile && self.alternate == alternate
    }

    func invitation(in inbox: DemoInbox, profile: UUID, alternate: Bool, locked: Bool) -> PeopleInvite? {
        guard matches(profile: profile, alternate: alternate, locked: locked),
              let invite = inbox.peopleInvites.first(where: { $0.id == inviteID }) else { return nil }
        if let group = invite.groupID {
            guard inbox.threads.contains(where: {
                $0.id == group && $0.isGroup && !$0.isLocked && !$0.isArchived && $0.people.mayInvite
            }) else { return nil }
        }
        return invite
    }
}

// Only synthetic, in-memory presentation data. No delivery state, storage or transport.
struct DemoInbox {
    let peopleOwner = UUID()
    var peopleInvites: [PeopleInvite] = []

    func deletion(for id: String, action: ContactDeletion.Action) -> ContactDeletion? {
        guard access.has(.app), let contact = threads.first(where: { $0.id == id }),
              contact.kind == .direct, !contact.isArchived, !contact.isLocked else { return nil }
        return ContactDeletion(action: action, name: contact.name,
                               owner: peopleOwner, target: id, instance: contact.people.instance,
                               pinVersion: access.appPINVersion)
    }

    func isCurrent(_ request: ContactDeletion) -> Bool {
        guard request.owner == peopleOwner, request.pinVersion == access.appPINVersion,
              let current = deletion(for: request.target, action: request.action) else { return false }
        return current.instance == request.instance && current.name == request.name
    }

    // An approving DemoPIN writes the request ID only after a successful .app check.
    mutating func confirm(_ request: ContactDeletion) -> Bool {
        guard isCurrent(request), access.consumeApproval(for: request.id) else { return false }
        delete(ids: [request.target], removeContacts: request.action == .remove)
        return true
    }

    mutating func createAccess(groupID: String?, incognito: Bool, limit: Int, batch: Bool,
                               expiry: Date?, protected: Bool) -> Bool {
        guard limit > 0, !batch || limit >= 2, expiry.map({ $0 > Date() }) ?? true else { return false }
        if let groupID {
            guard let group = threads.first(where: { $0.id == groupID && $0.isGroup }),
                  group.people.mayInvite, !group.isLocked, !group.isArchived else { return false }
            let reserved = peopleInvites.filter { $0.groupID == groupID && $0.refusal(at: Date()) == nil }
                .reduce(0) { $0 + $1.limit - $1.uses }
            guard limit <= group.people.available - reserved else { return false }
        } else if limit != 1 { return false }
        for _ in 0..<(batch ? limit : 1) {
            let code = protected ? String(Int.random(in: 100_000_000_000...999_999_999_999)) : nil
            peopleInvites.insert(PeopleInvite(groupID: groupID, incognito: incognito, limit: batch ? 1 : limit,
                                              expiry: expiry, code: code), at: 0)
        }
        return true
    }

    // A single local mutation after all validations. Only a synthetic identifier is shared.
    mutating func acceptAccess(_ id: UUID, code: String, now: Date = Date()) -> String? {
        guard let index = peopleInvites.firstIndex(where: { $0.id == id }) else { return "Convite desconhecido" }
        let invite = peopleInvites[index]
        if let error = invite.refusal(at: now) { return error }
        if let expected = invite.code, code != expected { return "Código incorreto" }
        let key = UUID().uuidString
        let name = "Alex " + String(key.prefix(4))
        if let groupID = invite.groupID {
            guard let g = threads.firstIndex(where: { $0.id == groupID && $0.isGroup }),
                  threads[g].people.mayInvite, !threads[g].isLocked, !threads[g].isArchived,
                  threads[g].people.available > 0 else { return "Grupo indisponível ou sem vagas" }
            threads[g].people.members.append(PeopleMember(id: key, name: name))
        } else {
            var contact = DemoThread(id: key, name: name, kind: .direct, bio: "Contacto de exemplo", unread: 0, messages: [])
            contact.people.consumedInvite = true
            if invite.incognito { contact.people.incognito = "Lua " + String(key.suffix(4)) }
            threads.insert(contact, at: 0)
        }
        peopleInvites[index].uses += 1
        if peopleInvites[index].uses == invite.limit { peopleInvites[index].code = nil }
        return nil
    }

    var expressions = DemoExpressions()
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
        ], people: PeopleState(members: [PeopleMember(id: "ines", name: "Inês Lopes")])),
        DemoThread(id: "notas", name: "O meu cofre", kind: .vault, bio: "", unread: 0, messages: [
            DemoMessage(text: "Lista para domingo\nÁgua, fruta e casaco.", outgoing: true, time: "08:45")
        ])
    ]

    func matching(_ kind: DemoThread.Kind, search: String, chatTab: Bool = false) -> [DemoThread] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return threads.filter {
            !$0.isArchived && ($0.people.channel ? chatTab : $0.kind == kind) && (term.isEmpty || $0.name.localizedStandardContains(term))
        }
    }

    func unread(_ kind: DemoThread.Kind) -> Int {
        threads.filter { ($0.people.channel ? kind == .direct : $0.kind == kind) && !$0.isLocked && !$0.isArchived && !$0.isMuted }.reduce(0) { $0 + $1.unread }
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
        guard let group = threads.first(where: { $0.id == source && $0.isGroup }),
              !group.people.left, !group.people.channel else { return [] }
        return group.people.members.compactMap { member in
            guard !member.blocked && !member.pending else { return nil }
            if let contact = threads.first(where: { $0.id == member.id }) {
                guard contact.kind == .direct, !contact.isBlocked, !contact.isLocked, !contact.isArchived else { return nil }
                return contact
            }
            return DemoThread(id: member.id, name: member.name, kind: .direct, bio: "", unread: 0, messages: [])
        }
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
              threads[i].canReact,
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
        guard items.count == ids.count,
              threads[destination].people.options.voice || !items.contains(where: { $0.media?.asset?.kind == .voice }) else { return false }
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
        guard threads[i].people.options.voice || !assets.contains(where: { $0.kind == .voice }) else { return false }
        if threads[i].isVault && !assets.isEmpty {
            let existing = threads[i].messages.filter { $0.media?.asset != nil }.count
            guard threads[i].vault.allowsFiles(existingMedia: existing, adding: assets.count) else { return false }
        }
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
