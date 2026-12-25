import Foundation
import PushKit

/// Receives the VoIP pushes iOS delivers when the notification extension
/// announces a call. The push carries a call id and nothing else.
@MainActor
final class XauCallPush: NSObject {
    static let shared = XauCallPush()
    private let registry = PKPushRegistry(queue: .main)

    func start() {
        guard registry.delegate == nil else { return }
        registry.delegate = self
        registry.desiredPushTypes = [.voIP]
    }
}

// The registry queue is the main queue.
extension XauCallPush: PKPushRegistryDelegate {
    // No server is given this token: calls are announced by the extension.
    nonisolated func pushRegistry(_ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials,
                                  for type: PKPushType) {}

    nonisolated func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {}

    nonisolated func pushRegistry(_ registry: PKPushRegistry, didReceiveIncomingPushWith payload: PKPushPayload,
                                  for type: PKPushType, completion: @escaping () -> Void) {
        let wake = type == .voIP ? CallWake(payload.dictionaryPayload) : nil
        MainActor.assumeIsolated {
            Task { @MainActor in
                await XauCallKit.shared.woke(wake)
                completion()
            }
        }
    }
}
