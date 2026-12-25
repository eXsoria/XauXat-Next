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
        /// The call was already on screen, put there by a push.
        case adopted(UUID)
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
        // Shown because of a push, before the engine has seen the invitation.
        var provisional = false
    }

    /// What to do with a VoIP push. iOS requires a call to be reported for
    /// every one; a push that cannot ring is reported and ended at once.
    enum Wake: Equatable, Sendable {
        case ring(UUID)
        case discard(UUID)
    }

    private static let unknown = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0))

    mutating func woke(id: String?, native: UUID = UUID()) -> Wake {
        guard let id, live == nil, !closed.contains(where: { $0.id == id }) else { return .discard(native) }
        live = Live(key: Key(chat: Self.unknown, id: id), native: native, outgoing: false, answered: false,
                    provisional: true)
        return .ring(native)
    }

    /// The engine never produced the invitation a push announced.
    mutating func unclaimed(_ native: UUID) -> Command? {
        guard let call = live, call.native == native, call.provisional else { return nil }
        _ = close(call)
        return .ended(native, .unanswered)
    }

    private var live: Live?
    // Calls already over. A signal that arrives late must not ring again.
    private var closed: [Key] = []

    var current: Key? { live?.key }
    var native: UUID? { live?.native }

    /// The name handed to the system. `nil` means protected.
    static func name(_ visible: String?) -> String {
        guard let visible, !visible.isEmpty else { return protectedName }
        return visible
    }

    /// An incoming invitation was seen. Returns nothing for a repeat, for a
    /// call that already ended, or while another call holds the line.
    mutating func incoming(_ key: Key, name: String?, native: UUID = UUID()) -> Command? {
        if var call = live, call.provisional, call.key.id == key.id, !closed.contains(key) {
            call = Live(key: key, native: call.native, outgoing: false, answered: call.answered)
            live = call
            return .adopted(call.native)
        }
        guard live == nil, !closed.contains(key) else { return nil }
        live = Live(key: key, native: native, outgoing: false, answered: false)
        return .incoming(native, name: Self.name(name))
    }

    mutating func outgoing(_ key: Key, name: String?, native: UUID = UUID()) -> Command? {
        guard live == nil, !closed.contains(key) else { return nil }
        live = Live(key: key, native: native, outgoing: true, answered: true)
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

    /// A call from a push that the engine has not matched to a conversation.
    var awaitingEngine: Bool { live?.provisional == true }

    /// The user ended or declined on the system screen. `nil` if already over.
    mutating func hangUp(_ native: UUID) -> Key? {
        guard let call = live, call.native == native else { return nil }
        return close(call)
    }

    /// Media is flowing. Reported once.
    mutating func connected(_ key: Key) -> Command? {
        guard var call = live, call.key == key, call.answered, !call.connected else { return nil }
        call.connected = true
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
