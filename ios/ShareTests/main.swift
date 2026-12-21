precondition(ShareKind.classify([]) == .invalid)
precondition(ShareKind.classify([[]]) == .invalid)
precondition(ShareKind.classify([[.text]]) == .text)
precondition(ShareKind.classify([[.link, .text]]) == .link)
precondition(ShareKind.classify([[.file, .link]]) == .file)
precondition(ShareKind.classify([[.image], [.image]]) == .invalid)
var session = ShareSelection()
let target = ShareSelection.samples[0]
precondition(!session.toggle(target, kind: .invalid))
precondition(session.toggle(target, kind: .text))
precondition(session.selected == target)
precondition(!session.toggle(ShareSelection.vault, kind: .movie))
precondition(session.selected == nil)
session.search = "exemplo"
session.comment = "exemplo"
precondition(session.toggle(target, kind: .link))
session.clear()
precondition(session.selected == nil && session.search.isEmpty && session.comment.isEmpty)
print("share-selection-ok")
