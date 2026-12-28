import Foundation
import UserNotifications

/// Keep previews generic, including on locked devices and during app restarts.
final class NotificationService: UNNotificationServiceExtension {
    private let lock = NSLock()
    private var completion: ((UNNotificationContent) -> Void)?

    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        lock.lock()
        completion = contentHandler
        lock.unlock()
        finish(ProtectedPreview(request.content.userInfo))
    }

    override func serviceExtensionTimeWillExpire() {
        finish(ProtectedPreview([:]))
    }

    private func finish(_ preview: ProtectedPreview) {
        lock.lock()
        let callback = completion
        completion = nil
        lock.unlock()
        guard let callback else { return }
        // Start from empty content. The original title, body, badge, sound,
        // thread identifier and attachments must not cross this boundary.
        let content = UNMutableNotificationContent()
        content.title = preview.title
        content.body = preview.body
        content.userInfo = preview.userInfo
        if preview.playsSound { content.sound = .default }
        callback(content)
    }
}
