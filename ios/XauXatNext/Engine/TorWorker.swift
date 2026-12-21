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
}

enum TorFailure: Error {
    case unavailable, revoked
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
                try channel.launch(token)
                launched = true
            }
            if activePath != path {
                try token.perform {}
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
