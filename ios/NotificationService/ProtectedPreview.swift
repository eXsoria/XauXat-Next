import Foundation

/// The extension has no profile, contacts, message database or network route.
/// Preserve just the opaque hint for the main app to authenticate on unlock.
struct ProtectedPreview {
    let title = "XauXat"
    let body = "Abre o XauXat para ver as novidades."
    // Use the system sound only for message-shaped pushes. Never copy
    // an APNs sound, badge, sender or preview supplied by the service.
    var playsSound: Bool { !userInfo.isEmpty }
    let userInfo: [AnyHashable: Any]

    init(_ raw: [AnyHashable: Any]) {
        guard let fields = raw["notificationData"] as? [AnyHashable: Any],
              fields["verification"] == nil, fields["checkMessages"] == nil,
              let nonce = fields["nonce"] as? String, Self.valid(nonce, bytes: 24...24),
              let message = fields["message"] as? String, Self.valid(message, bytes: 50...3088)
        else {
            userInfo = [:]
            return
        }
        userInfo = ["notificationData": ["nonce": nonce, "message": message]]
    }

    private static func valid(_ value: String, bytes: ClosedRange<Int>) -> Bool {
        guard (1...((bytes.upperBound + 2) / 3 * 4)).contains(value.utf8.count) else { return false }
        let base64 = value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let padded = base64 + String(repeating: "=", count: (4 - base64.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: padded), bytes.contains(data.count) else { return false }
        return data.base64EncodedString() == padded
    }
}
