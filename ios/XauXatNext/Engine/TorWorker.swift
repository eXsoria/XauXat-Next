import Foundation

struct TorRoute: Equatable {
    enum Path: Equatable { case wifi, cellular, otherOnline }
    let path: Path
    let port: UInt16
}

struct TorPath: Equatable {
    let kind: TorRoute.Path
    let ipv4: Bool
    let ipv6: Bool
    // In-memory path identity. Ignore ordering and changes in Wi-Fi cost
    // estimates. Never persist or log interfaces or gateway addresses.
    var interfaces: Set<Int> = []
    var gateways: Set<Int> = []
}

enum TorFailure: Error {
    case unavailable, revoked, preparing
}

// Confined to EmbeddedTor's main-actor callbacks. A replacement must not
// receive a stale publication through the previous subscriber's UUID.
final class TorSubscribers {
    private final class Listener {
        private let notify: (TorRoute?) -> Void
        private var granted: TorRoute?
        init(_ notify: @escaping (TorRoute?) -> Void) { self.notify = notify }

        func deliver(_ route: TorRoute?, force: Bool = false) {
            // current may already be nil when another listener removes us
            // mid-broadcast. Revoke our own grant before calling user code.
            guard force || granted != route else { return }
            granted = route
            notify(route)
        }
    }

    private var listeners: [UUID: Listener] = [:]
    private var current: TorRoute?
    var isEmpty: Bool { listeners.isEmpty }

    func subscribe(_ id: UUID, onRoute: @escaping (TorRoute?) -> Void) {
        let listener = Listener(onRoute)
        let old = listeners.updateValue(listener, forKey: id)
        old?.deliver(nil)
        if listeners[id] === listener { listener.deliver(current, force: current == nil) }
    }

    func unsubscribe(_ id: UUID) {
        listeners.removeValue(forKey: id)?.deliver(nil)
    }

    func replay(_ id: UUID) {
        if let current { listeners[id]?.deliver(current, force: true) }
    }

    func publish(_ route: TorRoute?) {
        guard current != route else { return }
        current = route
        for (id, listener) in listeners {
            guard current == route else { return }
            if listeners[id] === listener { listener.deliver(route) }
        }
    }
}

// Shared by the owner and worker. Revocation is synchronous. Only the
// nonblocking native launch and nonblocking writes may run while holding it.
final class TorPermit: @unchecked Sendable {
    private let lock = NSLock()
    private var valid = true

    fileprivate func revoke() {
        lock.lock()
        valid = false
        lock.unlock()
    }

    func perform<T>(_ action: () -> T) throws -> T {
        lock.lock()
        defer { lock.unlock() }
        guard valid else { throw TorFailure.revoked }
        return action()
    }
}

// The state owner invalidates the engine's previous sockets before publishing a
// new listener. Late results, including results from an earlier Wi-Fi network,
// can never reinstate a route.
struct TorPermission {
    private(set) var path: TorPath?
    private(set) var token = TorPermit()
    private(set) var route: TorRoute?

    mutating func transition(to next: TorPath?) -> Bool {
        guard next != path else { return false }
        reset(next)
        return true
    }

    mutating func reset(_ next: TorPath?) {
        token.revoke()
        token = TorPermit()
        path = next
        route = nil
    }

    mutating func complete(_ validation: TorPermit, port: UInt16?) -> Bool {
        guard token === validation, let path else { return false }
        let next = port.flatMap { $0 > 1 ? TorRoute(path: path.kind, port: $0) : nil }
        guard next != route else { return false }
        route = next
        return true
    }
}

protocol TorChannel: AnyObject {
    func launch(_ token: TorPermit) throws
    func configure(_ options: String, token: TorPermit?) throws
    func status(_ token: TorPermit) throws -> UInt16?
    func finish()
}

// Serialized on the Tor worker queue. The channel rechecks the permit
// immediately before the native call and each nonblocking control write.
final class TorWorker {
    private let channel: TorChannel
    private var launched = false
    private var terminal = false
    private var activePath: TorPath?

    init(channel: TorChannel) {
        self.channel = channel
    }

    func check(_ path: TorPath?, token: TorPermit) throws -> UInt16? {
        guard !terminal else { throw TorFailure.unavailable }
        do {
            guard let path else {
                // A request to turn the network off always runs, including
                // when the app has resumed while it waited in the queue.
                if activePath != nil {
                    try channel.configure("DisableNetwork=1", token: nil)
                    activePath = nil
                }
                return nil
            }
            try token.perform {}
            if !launched {
                // Retry a transient failure preparing protected storage only
                // before entering the single-use native launch function.
                do { try channel.launch(token) }
                catch TorFailure.preparing { return nil }
                launched = true
            }
            if activePath != path {
                try token.perform {}
                if activePath != nil {
                    // A change can arrive without a preceding offline event.
                    // Do not validate the previous network's circuit as new.
                    try channel.configure("DisableNetwork=1", token: nil)
                    activePath = nil
                }
                try channel.configure("ClientUseIPv4=\(path.ipv4 ? 1 : 0) ClientUseIPv6=\(path.ipv6 ? 1 : 0) DisableNetwork=0", token: token)
                activePath = path
            }
            try token.perform {}
            return try channel.status(token)
        } catch TorFailure.revoked {
            // The next queued stop or path change still owns the controller.
            return nil
        } catch {
            terminal = true
            channel.finish()
            throw TorFailure.unavailable
        }
    }
}
