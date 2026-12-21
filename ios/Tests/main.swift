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
