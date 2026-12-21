import Foundation

func testPeopleAccess() {
    var session = DemoInbox()
    let group = session.threads.firstIndex { $0.id == "trilhos" }!
    let free = session.threads[group].people.available
    let past = Date().addingTimeInterval(-30)
    let future = Date().addingTimeInterval(3600)
    precondition(!session.createAccess(groupID: "trilhos", incognito: false, limit: 1, batch: true, expiry: nil, protected: false))
    precondition(!session.createAccess(groupID: "trilhos", incognito: false, limit: 1, batch: false, expiry: past, protected: false))
    precondition(session.createAccess(groupID: "trilhos", incognito: false, limit: 2, batch: true, expiry: future, protected: true))
    precondition(!session.createAccess(groupID: "trilhos", incognito: false, limit: free, batch: false, expiry: nil, protected: false))
    let access = session.peopleInvites[0]
    let code = access.code!
    precondition(session.acceptAccess(access.id, code: "") != nil)
    precondition(session.acceptAccess(access.id, code: code, now: future) != nil)
    session.threads[group].isArchived = true
    precondition(session.acceptAccess(access.id, code: code) != nil)
    session.threads[group].isArchived = false
    precondition(session.acceptAccess(access.id, code: code) == nil)
    precondition(session.acceptAccess(access.id, code: code) != nil)
    precondition(session.peopleInvites[0].code == nil)
    precondition(session.threads[group].people.available == free - 1)
    session.peopleInvites[1].revoked = true
    let revoked = session.peopleInvites[1]
    precondition(session.acceptAccess(revoked.id, code: revoked.code!) != nil)
    session.threads[group].people.role = .member
    session.threads[group].people.options.membersCanSend = false
    session.threads[group].people.options.directMessages = true
    precondition(!session.threads[group].people.mayPost && session.threads[group].people.options.directMessages)
    precondition(session.createAccess(groupID: nil, incognito: true, limit: 1, batch: false, expiry: nil, protected: false))
    let direct = session.peopleInvites[0]
    precondition(session.acceptAccess(direct.id, code: "") == nil)
    precondition(session.threads[0].people.incognito != nil)
    precondition(session.acceptAccess(direct.id, code: "") != nil)
}

testPeopleAccess()

func testContactDeletion() {
    var session = DemoInbox()
    let before = session.threads[0]
    let id = before.id
    precondition(session.deletion(for: id, action: .remove) == nil)
    precondition(session.deletion(for: id, action: .clear) == nil)
    precondition(!session.access.has(.app))
    precondition(session.access.set("314159", for: .app))
    let remove = session.deletion(for: id, action: .remove)!
    let clear = session.deletion(for: id, action: .clear)!
    precondition(!session.confirm(clear) && !session.confirm(remove))
    precondition(session.access.check("000000", for: .app, approving: remove.id) == .retry(2))
    precondition(!session.confirm(remove))
    precondition(session.access.check("314159", for: .app, approving: clear.id) == .ok)
    var disabledPIN = session
    disabledPIN.access.remove(.app)
    precondition(!disabledPIN.confirm(clear) && !disabledPIN.confirm(remove))
    precondition(disabledPIN.threads[0].messages.count == before.messages.count)
    precondition(disabledPIN.access.set("314159", for: .app))
    precondition(!disabledPIN.confirm(clear))
    // Neither a different operation nor a different profile may use the pending challenge.
    precondition(!session.confirm(remove))
    var other = DemoInbox()
    other.threads = session.threads
    other.access = session.access
    precondition(!other.confirm(clear))
    precondition(session.threads[0].messages.count == before.messages.count)
    session.threads[0].isLocked = true
    precondition(!session.confirm(clear))
    session.threads[0].isLocked = false
    session.threads[0].isArchived = true
    precondition(!session.confirm(clear))
    session.threads[0].isArchived = false
    var replaced = session
    replaced.threads[0] = DemoInbox().threads[0]
    precondition(!replaced.confirm(clear))
    precondition(session.confirm(clear))
    precondition(session.threads[0].id == id && session.threads[0].messages.isEmpty && session.threads[0].cleared)
    session.append("Novo texto", to: id)
    precondition(!session.confirm(clear) && session.threads[0].messages.count == 1)
    precondition(session.access.check("314159", for: .app, approving: remove.id) == .ok)
    precondition(session.access.set("271828", for: .app))
    precondition(!session.confirm(remove))
    let refreshed = session.deletion(for: id, action: .remove)!
    precondition(session.access.check("271828", for: .app, approving: refreshed.id) == .ok)
    precondition(session.confirm(refreshed))
    precondition(!session.threads.contains { $0.id == id })
    precondition(session.threads[0].id == "tiago" && !session.threads[0].messages.isEmpty)
    precondition(session.deletion(for: "trilhos", action: .remove) == nil)
}

func testPeopleGroupRoles() {
    var group = DemoInbox().threads.first { $0.id == "trilhos" }!
    let original = group.people.options
    var changed = original
    changed.membersCanSend = false
    changed.directMessages = true
    let name = group.name
    for role in PeopleRole.allCases where role != .owner {
        group.people.role = role
        if role == .admin { precondition(group.people.mayInvite && group.people.role.manages) }
        precondition(!group.canEditPeopleOptions && !group.canEditGroupProfile)
        precondition(!group.saveGroupProfile("Outro", welcome: "Novo"))
        precondition(!group.savePeopleOptions(changed))
        precondition(group.name == name && group.bio.isEmpty && group.people.options == original)
    }
    group.people.role = .owner
    precondition(group.canEditGroupProfile && group.canEditPeopleOptions)
    precondition(group.saveGroupProfile("  Equipa  ", welcome: "Olá"))
    precondition(group.name == "Equipa" && group.bio == "Olá")
    precondition(group.savePeopleOptions(changed) && group.people.options == changed)
    group.people.role = .admin
    precondition(!group.saveGroupProfile("Novo", welcome: ""))
    precondition(!group.savePeopleOptions(original) && group.people.options == changed)
    group.people.role = .owner
    group.people.left = true
    precondition(!group.saveGroupProfile("Novo", welcome: "") && !group.savePeopleOptions(original))
}

testContactDeletion()
testPeopleGroupRoles()
print("people-permissions-ok")

var inbox = DemoInbox()
let start = inbox.threads.flatMap(\.messages).map(\.text)
precondition(inbox.matching(.direct, search: "  Inês ").map(\.id) == ["ines"])
precondition(inbox.matching(.group, search: "Inês").isEmpty)
precondition(inbox.matching(.vault, search: "").map(\.id) == ["notas"])
precondition(inbox.unread(.direct) == 1 && inbox.unread(.group) == 1)
inbox.markRead("ines")
precondition(inbox.unread(.direct) == 0 && inbox.unread(.group) == 1)
inbox.append(" \n ", to: "ines")
inbox.append("teste", to: "missing")
precondition(inbox.threads.flatMap(\.messages).map(\.text) == start)
for thread in inbox.threads {
    let count = thread.messages.count
    inbox.append("texto \(thread.id)", to: thread.id)
    let updated = inbox.threads.first { $0.id == thread.id }!
    precondition(updated.messages.count == count + 1)
    precondition(updated.messages.last?.outgoing == true)
    precondition(updated.messages.last?.text == "texto \(thread.id)")
}
precondition(inbox.threads.flatMap(\.messages).count == start.count + inbox.threads.count)
precondition(DemoInbox().threads.flatMap(\.messages).map(\.text) == start)
print("demo-inbox-ok")

func testReactionPermissions() {
    var chats = DemoInbox()
    let i = chats.threads.firstIndex { $0.id == "trilhos" }!
    let message = chats.threads[i].messages[0].id
    let reaction = DemoMessage.emoji[0]
    chats.react(reaction, to: message, in: "trilhos")
    precondition(chats.threads[i].messages[0].reactions == [reaction])
    chats.threads[i].people.options.reactions = false
    chats.react(reaction, to: message, in: "trilhos")
    precondition(chats.threads[i].messages[0].reactions == [reaction])
    chats.threads[i].people.options.reactions = true
    chats.threads[i].people.left = true
    chats.react(reaction, to: message, in: "trilhos")
    chats.react(DemoMessage.emoji[1], to: message, in: "trilhos")
    precondition(chats.threads[i].messages[0].reactions == [reaction])
}
testReactionPermissions()

func testConversationActions() {
    var chats = DemoInbox()
    let original = chats.threads[0].messages[0]
    let incoming = chats.threads[0].messages[1]
    chats.threads[0].draft = "rascunho"
    precondition(!chats.commitText("não", to: "ines", editing: incoming.id))
    precondition(!chats.commitText("não", to: "tiago", quoting: incoming.id))
    precondition(chats.commitText("revisto", to: "ines", editing: original.id))
    precondition(chats.threads[0].messages[0].id == original.id)
    precondition(chats.threads[0].messages[0].previousTexts == [original.text])
    precondition(chats.threads[0].draft == "rascunho")
    precondition(chats.commitText("Olá 🙂", to: "ines", quoting: incoming.id))
    precondition(chats.threads[0].messages.last?.quotedID == incoming.id)
    precondition(chats.threads[0].draft.isEmpty)
    precondition(chats.commitText("@Inês Lopes", to: "trilhos", mentions: ["ines"]))
    precondition(!chats.commitText("a", to: "trilhos", mentions: ["inexistente"]))
    for symbol in DemoMessage.emoji.prefix(4) {
        chats.react(symbol, to: incoming.id, in: "ines")
    }
    precondition(chats.threads[0].messages[1].reactions.count == 3)
    chats.react("👍", to: incoming.id, in: "ines")
    precondition(chats.threads[0].messages[1].reactions.count == 2)
    let ids: Set<UUID> = [incoming.id, original.id]
    let oldCount = chats.threads[1].messages.count
    chats.threads[1].isLocked = true
    precondition(!chats.forward(ids, from: "ines", to: "tiago"))
    chats.threads[1].isLocked = false
    chats.threads[0].messages[0].protectedContent = true
    precondition(chats.threads[0].messages[0].previewText == "Conteúdo protegido")
    precondition(!chats.forward(ids, from: "ines", to: "tiago"))
    precondition(chats.threads[1].messages.count == oldCount)
    precondition(!chats.commitText("não", to: "ines", quoting: original.id))
    chats.threads[0].messages[0].protectedContent = false
    precondition(chats.forward(ids, from: "ines", to: "tiago"))
    let copies = chats.threads[1].messages.suffix(2)
    precondition(copies.map(\.text) == ["revisto", incoming.text])
    precondition(copies.allSatisfy { !ids.contains($0.id) && $0.forwarded && !$0.editable && $0.reactions.isEmpty })
    chats.threads[3].draftMentions = ["ines": "@Inês"]
    chats.delete(ids: ["trilhos"], removeContacts: false)
    precondition(chats.threads[3].draftMentions.isEmpty)
    chats.removeMessages(ids, in: "tiago")
    precondition(chats.threads[1].messages.count == oldCount + 2)
    chats.removeMessages(ids, in: "ines")
    precondition(chats.threads[0].messages.count == 1)
    precondition(!chats.commitText("não", to: "ines", editing: original.id))
}
testConversationActions()
print("message-actions-ok")

var samples = DemoInbox()
var gate = DemoAccess()
precondition(!gate.set("12", for: .app))
precondition(gate.set("314159", for: .app))
precondition(!gate.set("314159", for: .decoy))
precondition(gate.set("271828", for: .decoy))
precondition(gate.check("271828", for: .app, atLockScreen: true) == .decoy)
gate.linkArchive()
precondition(gate.check("271828", for: .archive, now: 0) == .retry(2))
precondition(gate.check("000000", for: .archive, now: 0) == .retry(1))
precondition(gate.check("000000", for: .app, now: 0) == .suspended)
precondition(gate.check("314159", for: .app, now: 3599) == .suspended)
precondition(gate.check("314159", for: .archive, now: 3600) == .ok)
precondition(gate.set("123456", for: .archive))
precondition(!gate.linkedArchive)
samples.threads[0].isLocked = true
precondition(samples.unread(.direct) == 0)
samples.threads[0].isArchived = true
precondition(samples.matching(.direct, search: "Inês").isEmpty)
samples.delete(ids: ["tiago","invalid"], removeContacts: true)
precondition(samples.threads.count == 5)
samples.delete(ids: ["tiago"], removeContacts: false)
precondition(samples.threads[1].messages.isEmpty && samples.threads[1].cleared)
samples.delete(ids: ["tiago"], removeContacts: true)
precondition(samples.threads.count == 4 && !samples.threads[0].messages.isEmpty)
print("demo-privacy-ok")

func testVaultTransactions() {
    var profile = DemoInbox()
    var extra = DemoThread(id: "extra", name: "Viagem", kind: .vault, bio: "", unread: 0, messages: [])
    extra.vault.files = [DemoVault.File(name: "exemplo.txt")]
    // Suspension after confirming digit six, before the modal finishes dismissal.
    var staged = profile.access
    precondition(staged.set("271828", for: .thread("cancelled")))
    staged = profile.access
    precondition(!profile.access.has(.thread("cancelled")))
    precondition(!profile.createVault(extra, staged: staged))
    precondition(staged.set("271828", for: .thread("extra")))
    precondition(profile.createVault(extra, staged: staged))
    precondition(profile.access.has(.thread("extra")))
    precondition(!profile.createVault(extra, staged: staged))
    profile.append("nota local", to: "extra")

    let ids = ["extra", "notas"]
    let initial = profile.threads.flatMap(\.messages).map(\.text)
    precondition(VaultDeletion(ids, in: profile) == nil)
    precondition(!profile.access.has(.thread("notas")))
    precondition(profile.access.set("314159", for: .thread("notas")))
    let batch = VaultDeletion(ids, in: profile)!
    precondition(batch.verified("notas") == nil)
    precondition(profile.access.check("271828", for: .thread("extra")) == .ok)
    let cancelledAtLast = batch.verified("extra")!
    precondition(!cancelledAtLast.commit(to: &profile))
    precondition(profile.threads.flatMap(\.messages).map(\.text) == initial)
    precondition(profile.threads.last?.vault.files.count == 1)

    precondition(profile.access.check("314159", for: .thread("notas")) == .ok)
    let complete = cancelledAtLast.verified("notas")!
    var invalidated = profile
    invalidated.access.remove(.thread("extra"))
    precondition(!complete.commit(to: &invalidated))
    precondition(invalidated.threads.flatMap(\.messages).map(\.text) == initial)
    precondition(complete.commit(to: &profile))
    precondition(profile.threads.filter(\.isVault).count == 2)
    precondition(profile.threads.filter(\.isVault).allSatisfy {
        $0.messages.isEmpty && $0.vault.files.isEmpty && profile.access.has(.thread($0.id))
    })
    precondition(profile.threads.first?.messages.first?.text == initial.first)
}
testVaultTransactions()
print("demo-vault-transactions-ok")
func testDemoMedia() {
    var sample = DemoInbox()
    let media = Array(DemoAsset.gallery.prefix(2))
    let source = sample.threads[0].messages[0].id
    let code = DemoCode(value: "amostra", limit: 3, erase: true)
    let before = sample.threads[0].messages.count
    sample.threads[0].draft = "texto seguinte"
    precondition(!sample.commitMedia(media, to: "ines", caption: "foto", quoting: UUID(), protection: .normal, code: nil, consumeDraft: true))
    precondition(!sample.commitMedia(media, to: "ines", caption: "foto", quoting: source, protection: .normal, code: code, consumeDraft: true))
    precondition(sample.threads[0].messages.count == before)
    precondition(sample.commitMedia(media, to: "ines", caption: "foto", quoting: source, protection: .normal, code: nil, consumeDraft: true))
    let batch = Array(sample.threads[0].messages.suffix(2))
    precondition(batch[0].quotedID == nil && batch[0].media?.caption == "")
    precondition(batch[1].quotedID == source && batch[1].media?.caption == "foto")
    precondition(sample.threads[0].draft == "texto seguinte")
    precondition(sample.forward([batch[0].id], from: "ines", to: "tiago"))
    precondition(sample.threads[1].messages.last?.media?.asset == media.first)
    precondition(sample.commitMedia([], to: "ines", caption: "reservado", quoting: nil, protection: .normal, code: code, consumeDraft: false))
    let lockedItem = sample.threads[0].messages.last!
    precondition(lockedItem.text == "Conteúdo protegido" && lockedItem.protectedContent && !lockedItem.editable)
    precondition(!sample.forward([lockedItem.id], from: "ines", to: "tiago"))
    precondition(!sample.commitText("resposta", to: "ines", quoting: lockedItem.id))
    var locked = lockedItem.media!
    precondition(locked.check("amostra"))
    for _ in 0..<3 { precondition(!locked.check("erro")) }
    precondition(locked.status == .removed && locked.caption.isEmpty && !locked.check("amostra"))
    var once = DemoMedia(asset: media[0], caption: "uma vez", policy: .once(save: false))
    precondition(once.restricted)
    once.discard(.viewed)
    precondition(once.asset == nil && !once.check(""))
    sample.threads[0].canSend = false
    precondition(!sample.commitMedia(media, to: "ines", caption: "foto", quoting: nil, protection: .normal, code: nil, consumeDraft: true))
}
testDemoMedia()
print("demo-media-ok")

func testSharedAppLock() {
    var b = DemoAccess()
    var a = DemoAccess()
    var session = DemoAccess()
    let request = UUID()
    precondition(b.set("312645", for: .app))
    precondition(b.set("321456", for: .thread("ines")))
    precondition(b.check("312645", for: .app, approving: request) == .ok)
    session.adoptAppLock(from: b)
    a.adoptAppLock(from: session)
    precondition(a.has(.app) && !a.has(.thread("ines")) && !a.consumeApproval(for: request))
    precondition(a.check("000000", for: .app) == .retry(2))
    session.adoptAppLock(from: a)
    b.adoptAppLock(from: session)
    precondition(b.check("000000", for: .app) == .retry(1))
    precondition(b.has(.thread("ines")) && !b.consumeApproval(for: request))
    precondition(b.check("312645", for: .app) == .ok)
}
testSharedAppLock()
func testIntegratedPolicies() {
    var profile = DemoInbox()
    guard let group = profile.threads.firstIndex(where: { $0.id == "trilhos" }),
          let vault = profile.threads.firstIndex(where: { $0.id == "notas" }) else { fatalError() }
    precondition(profile.mentionCandidates(for: "trilhos").map(\.id) == ["ines"])
    profile.threads[group].people.members[0].blocked = true
    precondition(profile.mentionCandidates(for: "trilhos").isEmpty)
    profile.threads[group].people.options.reactions = false
    let message = profile.threads[group].messages[0].id
    profile.react("👍", to: message, in: "trilhos")
    precondition(profile.threads[group].messages[0].reactions.isEmpty)
    profile.threads[vault].vault.freePreview = true
    let pair = Array(DemoAsset.gallery.prefix(2))
    func addPair() -> Bool {
        profile.commitMedia(pair, to: "notas", caption: "", quoting: nil, protection: .normal,
                            code: nil, consumeDraft: false)
    }
    precondition(addPair() && addPair())
    let count = profile.threads[vault].messages.count
    precondition(!addPair() && profile.threads[vault].messages.count == count)
}
testIntegratedPolicies()
print("integrated-ui-ok")

func testOneUseMedia() {
    let photo = DemoAsset.gallery[0]
    var once = DemoMedia(asset: photo, caption: "foto", policy: .once(save: false))
    precondition(once.preview("")?.asset == photo)
    precondition(once.status == .viewed && once.preview("") == nil)

    var held = DemoMedia(asset: photo, caption: "teste", policy: .hold)
    // Opening then cancelling before a press must not consume the photo.
    precondition(held.preview("")?.asset == photo && held.status == .available)
    precondition(held.preview("")?.caption == "teste")
    precondition(held.revealHeldPhoto())
    precondition(!held.revealHeldPhoto() && held.preview("") == nil)
    precondition(held.caption.isEmpty && held.asset == nil)

    let sample = DemoAsset(kind: .voice, label: "Voz", symbol: "waveform")
    var voice = DemoMedia(asset: sample, caption: "", policy: .once(save: false))
    precondition(voice.preview("")?.asset == sample && voice.status == .available)
    precondition(!voice.playAudio { _ in false })
    precondition(voice.status == .available && voice.preview("")?.asset == sample)
    precondition(voice.playAudio { $0 == sample })
    precondition(voice.status == .viewed && voice.asset == nil && voice.preview("") == nil)
    precondition(!voice.playAudio { _ in fatalError("A segunda reprodução não devia iniciar") })
}
testOneUseMedia()
print("demo-one-use-ok")

func testAlternatePINs() {
    var access = DemoAccess()
    precondition(!access.set("222222", for: .decoy))
    precondition(access.set("111111", for: .app))
    precondition(!access.set("333333", for: .duress))
    precondition(!access.promoteAlternate())
    precondition(access.set("222222", for: .decoy))
    precondition(access.set("333333", for: .duress))
    var alternate = access.forAlternateProfile()
    precondition(!alternate.has(.duress) && !alternate.has(.decoy))
    precondition(alternate.check("111111", for: .app) == .retry(2))
    precondition(alternate.check("222222", for: .app) == .ok)
    precondition(access.check("333333", for: .app) == .retry(2))
    precondition(access.check("333333", for: .app, atLockScreen: true) == .duress)
    precondition(access.promoteAlternate() && !access.has(.duress))
    precondition(access.check("111111", for: .app, atLockScreen: true) == .retry(2))
    precondition(access.check("333333", for: .app, atLockScreen: true) == .ok)
    precondition(access.check("222222", for: .app, atLockScreen: true) == .decoy)
}
testAlternatePINs()
print("demo-alternate-ok")

func testDemoInviteLinks() {
    var inbox = DemoInbox()
    let owner = UUID()
    precondition(inbox.createAccess(groupID: "trilhos", incognito: false, limit: 1, batch: false,
                                    expiry: nil, protected: true))
    let invite = inbox.peopleInvites[0]
    func parse(_ text: String) -> DemoInviteLink? {
        guard let url = URL(string: text) else { return nil }
        return DemoInviteLink(url, profile: owner, alternate: false)
    }
    let link = parse(invite.demoLink)!
    precondition(link.inviteID == invite.id)
    precondition(invite.demoLink == "xauxat-next-demo://invite/XAUXAT-DEMO-" + invite.id.uuidString)
    for input in ["simplex:/invitation", "https://example.org/" + invite.payload,
                  "xauxat-next-demo://other/" + invite.payload, "xauxat-next-demo://invite/invalid",
                  "xauxat-next-demo://user@invite/" + invite.payload, "xauxat-next-demo://invite:80/" + invite.payload,
                  invite.demoLink + "?profile=1", invite.demoLink + "#code", invite.demoLink + "/",
                  invite.demoLink.replacingOccurrences(of: "XAUXAT-", with: "%58AUXAT-")] {
        precondition(parse(input) == nil)
    }
    func resolve(_ box: DemoInbox, _ profile: UUID, _ alternate: Bool, _ locked: Bool) -> PeopleInvite? {
        link.invitation(in: box, profile: profile, alternate: alternate, locked: locked)
    }
    precondition(resolve(inbox, UUID(), false, false) == nil)
    precondition(resolve(inbox, owner, true, false) == nil)
    precondition(resolve(inbox, owner, false, true) == nil)
    precondition(resolve(DemoInbox(), owner, false, false) == nil)
    let group = inbox.threads.firstIndex { $0.id == "trilhos" }!
    inbox.threads[group].isLocked = true
    precondition(resolve(inbox, owner, false, false) == nil)
    inbox.threads[group].isLocked = false
    precondition(resolve(inbox, owner, false, false)?.id == invite.id)
    precondition(inbox.peopleInvites[0].uses == 0)
    precondition(inbox.createAccess(groupID: "trilhos", incognito: false, limit: 3, batch: false,
                                    expiry: nil, protected: false))
    let multi = inbox.peopleInvites[0]
    var request = parse(multi.demoLink)!
    for _ in 0..<2 {
        request.accept(in: &inbox, code: "", profile: owner, alternate: false, locked: false)
    }
    precondition(inbox.peopleInvites[0].uses == 1 && request.result != nil)
    var next = parse(multi.demoLink)!
    next.accept(in: &inbox, code: "", profile: owner, alternate: false, locked: false)
    precondition(inbox.peopleInvites[0].uses == 2)
    precondition(inbox.acceptAccess(link.inviteID, code: "") != nil)
    precondition(inbox.acceptAccess(link.inviteID, code: invite.code!) == nil)
    precondition(inbox.acceptAccess(link.inviteID, code: invite.code!) != nil)
}
testDemoInviteLinks()
print("demo-invite-links-ok")
