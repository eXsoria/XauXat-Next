import UIKit

/// What a call keeps when the app leaves the screen. Nothing here widens
/// what can be read: a background or locked iPhone closes the conversation
/// of a call like every other one, and only flowing audio goes on.
enum XauCallPresence {
    /// The conversation of a call keeps its engine while the app is only
    /// covered, by Control Center or by the system call screen.
    static func open(_ state: UIApplication.State, protected: Bool, call: Bool) -> Bool {
        guard protected else { return false }
        return state == .active || (call && state == .inactive)
    }

    /// Whether a lifecycle event closes a conversation or the Tor route.
    static func closes(on event: Notification.Name, call: Bool) -> Bool {
        !(call && event == UIApplication.willResignActiveNotification)
    }

    /// Audio that already flows outlives the lock, as long as the system
    /// call screen shows the call: without it nothing on a locked iPhone
    /// says the microphone is live or lets the user hang up. A call still
    /// ringing or negotiating needs the conversation and ends with it.
    static func keepsAudio(connected: Bool, stopped: Bool, system: Bool) -> Bool {
        connected && !stopped && system
    }

    /// The engine ends an answered call when its conversation opens again.
    /// The position of a call that only kept its audio stays closed.
    static func waits(position: Int, owner: UUID, call: (owner: UUID, position: Int)?) -> Bool {
        call.map { $0.owner == owner && $0.position == position } ?? false
    }
}
