import Foundation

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
