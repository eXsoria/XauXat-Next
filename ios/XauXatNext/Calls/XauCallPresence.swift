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

    /// A call goes on as audio alone only after a lock that chose to keep
    /// it. A conversation that became unreadable any other way (contact
    /// deleted, conversation archived, engine failure) ends the call.
    static func audioOnly(kept: Bool, keepsAudio: Bool, readable: Bool) -> Bool {
        kept && keepsAudio && !readable
    }

    /// Flowing audio with no call screen at all: the app hides its own as
    /// soon as it is covered, and the system shows none. A call still being
    /// set up is spared, it may be waiting for the system screen.
    static func unseen(connected: Bool, system: Bool, state: UIApplication.State) -> Bool {
        connected && !system && state != .active
    }

    /// Whether the audio may go on now. Audio the system screen shows needs
    /// nothing else; any other needs an open, unlocked app.
    static func runs(flowing: Bool, system: Bool, protected: Bool, state: UIApplication.State) -> Bool {
        (flowing && system) || (protected && state != .background)
    }

    /// Negotiation may run while covered. Opening the microphone requires
    /// either the visible app or a system call no longer waiting for an answer.
    static func canCapture(state: UIApplication.State, protected: Bool, ready: Bool, held: Bool) -> Bool {
        if held { return true }
        return protected && (state == .active || (state == .inactive && ready))
    }

    enum Step: Equatable { case signal, listen, end }

    /// What a running call does next. Asked several times a second, so a
    /// call the system screen stopped showing ends even when no lifecycle
    /// event says so.
    static func step(readable: Bool, audioOnly: Bool, unseen: Bool) -> Step {
        if unseen { return .end }
        if readable { return .signal }
        return audioOnly ? .listen : .end
    }

    /// The engine ends an answered call when its conversation opens again.
    /// The position of a call that only kept its audio stays closed.
    static func waits(position: Int, owner: UUID, call: (owner: UUID, position: Int)?) -> Bool {
        call.map { $0.owner == owner && $0.position == position } ?? false
    }
}
