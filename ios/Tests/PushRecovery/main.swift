import Foundation

// Only the contact count depends on the UI module.
enum XauContactSlots { static let count = 128 }

func verification(_ value: UInt8) -> XauPushChallenge {
    let nonce = Data(repeating: value, count: 24).base64EncodedString()
    let encrypted = Data(repeating: value, count: 3088).base64EncodedString()
    let payload: [AnyHashable: Any] = ["aps": ["content-available": 1],
                                      "notificationData": ["nonce": nonce, "verification": encrypted]]
    guard case let .verification(challenge) = XauPushEvent(payload) else {
        fatalError("Expected APNs verification, not a message")
    }
    return challenge
}

var pending = XauPendingVerification()
let first = verification(1)
let replacement = verification(2)
pending.receive(first, now: 5)
precondition(pending.current(now: 75) == first)
pending.receive(replacement, now: 90)
pending.consume(first)
precondition(pending.current(now: 100) == replacement)
precondition(pending.current(now: 390) == nil)
pending.receive(first, now: 400)
pending.consume(first)
precondition(pending.current(now: 401) == nil)

var retry = XauPushRetries()
precondition(retry.next() == 2_000_000_000)
precondition(retry.next() == 8_000_000_000)
precondition(retry.next() == nil)
var delayed = XauPushRetries()
precondition(delayed.next(waitingForApple: true) == 20_000_000_000)
precondition(delayed.next(waitingForApple: true) == 60_000_000_000)
precondition(delayed.next(waitingForApple: true) == nil)
print("push recovery ok")
