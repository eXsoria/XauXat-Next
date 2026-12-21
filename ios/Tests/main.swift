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
