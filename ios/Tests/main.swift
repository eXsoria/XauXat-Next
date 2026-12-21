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
