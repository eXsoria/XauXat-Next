import Foundation

let nonce = Data(repeating: 9, count: 24).base64EncodedString()
let sealed = Data(repeating: 4, count: 300).base64EncodedString()
let fields = ["message": sealed, "nonce": nonce]
let untrusted: [AnyHashable: Any] = [
    "aps": ["alert": "private text", "badge": 42, "thread-id": "former chat"],
    "notificationData": fields.merging(["name": "private text"]) { _, rhs in rhs },
    "contact": "private text"
]
let preview = ProtectedPreview(untrusted)
precondition(!preview.title.contains("private") && !preview.body.contains("private"))
precondition(preview.userInfo.count == 1 && preview.playsSound)
precondition(preview.userInfo["notificationData"] as? [String: String] == fields)
for bad in [
    ["nonce": nonce, "message": sealed, "verification": sealed],
    ["nonce": nonce, "message": "file:///local"],
    ["nonce": nonce, "message": String(repeating: "A", count: 4121)],
    ["nonce": "x", "message": sealed],
    ["nonce": nonce, "verification": sealed]
] {
    let invalid = ProtectedPreview(["notificationData": bad])
    precondition(invalid.userInfo.isEmpty && !invalid.playsSound)
}
print("protected-preview-ok")
