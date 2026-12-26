import Foundation

/// Keeps the system call screen and the engine's call signals in step.
/// It knows nothing of CallKit: it decides what to report and what to ignore,
/// so duplicate, late and out-of-order events can be tested without a device.
struct CallLedger {
    /// A call as the engine names it: the conversation and the call id.
    struct Key: Hashable, Sendable {
        let chat: UUID
        let id: String
    }

    enum End: Equatable, Sendable { case remote, unanswered, failed, answeredElsewhere }

    enum Command: Equatable, Sendable {
        case incoming(UUID, name: String)
        case outgoing(UUID, name: String)
        case connected(UUID)
        case ended(UUID, End)
    }

    /// Shown instead of a name whenever the conversation or profile is protected.
    static let protectedName = "XauXat"
    private static let remembered = 32

    private struct Live {
        let key: Key
        let native: UUID
        let outgoing: Bool
        var answered: Bool
        var connected = false
    }

    private var live: Live?
    // Calls already over. A signal that arrives late must not ring again.
    private var closed: [Key] = []

    var current: Key? { live?.key }
    var native: UUID? { live?.native }

    /// An incoming call nobody answered yet.
    var ringing: Bool { live.map { !$0.outgoing && !$0.answered } ?? false }

    /// The system screen shows this call as connected: an outgoing call,
    /// or an incoming one whose answer went through the system. A call
    /// the system refused to answer is live here but not held.
    func holds(_ key: Key) -> Bool {
        live.map { $0.key == key && $0.connected } ?? false
    }

    /// The system call to answer when the user answers inside the app.
    /// `nil` once it was answered, on either screen: the system is asked
    /// only once.
    func answerable(_ key: Key) -> UUID? {
        guard ringing, live?.key == key else { return nil }
        return live?.native
    }

    /// The name handed to the system. `nil` means protected.
    static func name(_ visible: String?) -> String {
        guard let visible, !visible.isEmpty else { return protectedName }
        return visible
    }

    /// An incoming invitation was seen. Returns nothing for a repeat, for a
    /// call that already ended, or while another call holds the line.
    mutating func incoming(_ key: Key, name: String?, native: UUID = UUID()) -> Command? {
        guard live == nil, !closed.contains(key) else { return nil }
        live = Live(key: key, native: native, outgoing: false, answered: false)
        return .incoming(native, name: Self.name(name))
    }

    mutating func outgoing(_ key: Key, name: String?, native: UUID = UUID()) -> Command? {
        guard live == nil, !closed.contains(key) else { return nil }
        live = Live(key: key, native: native, outgoing: true, answered: false)
        return .outgoing(native, name: Self.name(name))
    }

    /// The system refused to show the call (Do Not Disturb, blocked, limits).
    mutating func refused(_ native: UUID) -> Key? {
        guard let call = live, call.native == native else { return nil }
        return close(call)
    }

    /// The user answered on the system screen. `nil` if that call is gone.
    mutating func answer(_ native: UUID) -> Key? {
        guard var call = live, call.native == native, !call.outgoing, !call.answered else { return nil }
        call.answered = true
        live = call
        return call.key
    }

    /// The user ended or declined on the system screen. `nil` if already over.
    mutating func hangUp(_ native: UUID) -> Key? {
        guard let call = live, call.native == native else { return nil }
        return close(call)
    }

    /// Media is flowing. Reported once.
    mutating func connected(_ key: Key) -> Command? {
        guard var call = live, call.key == key, call.answered || call.outgoing, !call.connected else { return nil }
        call.connected = true
        call.answered = true
        live = call
        return .connected(call.native)
    }

    /// The engine no longer has this call. An invitation that was never
    /// answered is a missed call; anything else ended on the other side.
    mutating func ended(_ key: Key, failed: Bool = false, elsewhere: Bool = false) -> Command? {
        guard let call = live, call.key == key else {
            remember(key)
            return nil
        }
        _ = close(call)
        if failed { return .ended(call.native, .failed) }
        if !call.answered { return .ended(call.native, elsewhere ? .answeredElsewhere : .unanswered) }
        return .ended(call.native, .remote)
    }

    /// The system dropped every call. Returns what the engine must end.
    mutating func reset() -> Key? {
        guard let call = live else { return nil }
        return close(call)
    }

    /// Forget everything when the account is locked or changed.
    mutating func lock() -> UUID? {
        let native = live?.native
        live = nil
        closed.removeAll()
        return native
    }

    private mutating func close(_ call: Live) -> Key {
        live = nil
        remember(call.key)
        return call.key
    }

    private mutating func remember(_ key: Key) {
        guard !closed.contains(key) else { return }
        closed.append(key)
        if closed.count > Self.remembered { closed.removeFirst(closed.count - Self.remembered) }
    }
}
