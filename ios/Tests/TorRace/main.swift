// Standalone test of the production worker. No Tor binary or network access.
import Foundation
import Dispatch

final class RecordingChannel: TorChannel {
    var events: [String] = []
    var beforeLaunch: (() -> Void)?
    var beforeWrite: (() -> Void)?
    var preparing = false
    var port: UInt16? = 49000

    func launch(_ token: TorPermit) throws {
        if preparing { throw TorFailure.preparing }
        beforeLaunch?()
        try token.perform { events.append("launch") }
    }

    func configure(_ options: String, token: TorPermit?) throws {
        if let token {
            precondition(options.hasSuffix("DisableNetwork=0"))
            beforeWrite?()
            try token.perform { events.append("enable") }
        } else {
            precondition(options == "DisableNetwork=1")
            events.append("disable")
        }
    }

    func status(_ token: TorPermit) throws -> UInt16? {
        try token.perform { events.append("status") }
        return port
    }

    func finish() { fatalError("Revocation must not terminate the control channel") }
}

let wifi = TorPath(kind: .wifi, ipv4: true, ipv6: true)

func heldWorker() {
    var permission = TorPermission()
    let channel = RecordingChannel()
    let worker = TorWorker(channel: channel)
    let queue = DispatchQueue(label: "tor.test")
    queue.suspend()
    permission.reset(wifi)
    let token = permission.token
    queue.async {
        let port = try! worker.check(wifi, token: token)
        precondition(port == nil)
    }
    permission.reset(nil)
    let stop = permission.token
    queue.async { _ = try! worker.check(nil, token: stop) }
    queue.resume()
    queue.sync {}
    precondition(channel.events.isEmpty)
}

func revokeBeforeSystemCall(launch: Bool) {
    var permission = TorPermission()
    let channel = RecordingChannel()
    let worker = TorWorker(channel: channel)
    permission.reset(wifi)
    let token = permission.token
    let revoke = { permission.reset(nil) }
    if launch { channel.beforeLaunch = revoke } else { channel.beforeWrite = revoke }
    let port = try! worker.check(wifi, token: token)
    precondition(port == nil)
    precondition(channel.events == (launch ? [] : ["launch"]))

    channel.beforeLaunch = nil
    channel.beforeWrite = nil
    permission.reset(wifi)
    let next = try! worker.check(wifi, token: permission.token)
    precondition(next == 49000)
    permission.reset(nil)
    let stop = permission.token
    permission.reset(wifi)
    _ = try! worker.check(nil, token: stop)
    precondition(channel.events == ["launch", "enable", "status", "disable"])
}

func independentSubscriptions() {
    let subscribers = TorSubscribers()
    let first = UUID(), second = UUID()
    let route = TorRoute(path: .wifi, port: 49000)
    let other = TorRoute(path: .cellular, port: 49001)
    var a: [TorRoute?] = [], b: [TorRoute?] = []
    subscribers.subscribe(first) { a.append($0) }
    subscribers.publish(route)
    subscribers.subscribe(second) { b.append($0) }
    subscribers.replay(second)
    subscribers.publish(route)
    precondition(a == [nil, route] && b == [route, route])
    subscribers.unsubscribe(second)
    precondition(!subscribers.isEmpty)
    subscribers.publish(nil)
    subscribers.publish(other)
    precondition(a == [nil, route, nil, other] && b == [route, route, nil])
    subscribers.subscribe(first) { b.append($0) }
    subscribers.unsubscribe(first)
    precondition(a.last! == nil && b.suffix(2).elementsEqual([other, nil]))
    precondition(subscribers.isEmpty)
}

func removalWhilePublishing() {
    let subscribers = TorSubscribers()
    let ids = [UUID(), UUID()]
    var grants = 0
    for (n, id) in ids.enumerated() {
        subscribers.subscribe(id) { route in
            if route != nil {
                grants += 1
                subscribers.unsubscribe(ids[1 - n])
            }
        }
    }
    subscribers.publish(TorRoute(path: .wifi, port: 49000))
    precondition(grants == 1)
    ids.forEach { subscribers.unsubscribe($0) }
}

func revokeWhileRemovingPeer(replace: Bool) {
    let subscribers = TorSubscribers()
    let ids = [UUID(), UUID()]
    let granted = TorRoute(path: .wifi, port: 49000)
    var events = [[TorRoute?](), [TorRoute?]()]
    var replacements = [[TorRoute?](), [TorRoute?]()]
    for (n, id) in ids.enumerated() {
        subscribers.subscribe(id) { value in
            events[n].append(value)
            guard value == nil, events[n].count > 1 else { return }
            let peer = 1 - n
            if replace {
                subscribers.subscribe(ids[peer]) { replacements[peer].append($0) }
            } else {
                subscribers.unsubscribe(ids[peer])
            }
        }
    }
    subscribers.publish(granted)
    subscribers.publish(nil)
    precondition(events.allSatisfy { $0 == [nil, granted, nil] })
    if replace {
        subscribers.publish(granted)
        ids.forEach { subscribers.unsubscribe($0) }
        precondition(replacements.allSatisfy { $0 == [nil, granted, nil] })
    }
    precondition(subscribers.isEmpty)
}

func recoverOnIdle() throws {
    let channel = RecordingChannel()
    let worker = TorWorker(channel: channel)
    var gate = TorPermission()
    precondition(gate.transition(to: wifi))
    let original = gate.token
    channel.preparing = true
    let cold = try worker.check(wifi, token: original)
    precondition(cold == nil && channel.events.isEmpty)
    channel.preparing = false
    let first = try worker.check(wifi, token: original)
    precondition(gate.complete(original, port: first))
    for _ in 0..<100 {
        precondition(!gate.transition(to: wifi))
        precondition(gate.token === original && gate.route?.port == 49000)
    }
    channel.port = nil
    let lost = try worker.check(wifi, token: original)
    precondition(gate.complete(original, port: lost) && gate.route == nil)
    channel.port = 49002
    let recovered = try worker.check(wifi, token: original)
    precondition(gate.complete(original, port: recovered) && gate.route?.port == 49002)
    precondition(channel.events == ["launch", "enable", "status", "status", "status"])
    let mobile = TorPath(kind: .cellular, ipv4: false, ipv6: true)
    for path in [mobile, wifi, TorPath(kind: .wifi, ipv4: true, ipv6: true, interfaces: [7]),
                 TorPath(kind: .wifi, ipv4: true, ipv6: true, interfaces: [7], gateways: [98])] {
        let previous = gate.token
        precondition(gate.transition(to: path))
        precondition(gate.route == nil && !gate.complete(previous, port: 49002))
        let port = try worker.check(path, token: gate.token)
        let token = gate.token
        precondition(channel.events.suffix(3).elementsEqual(["disable", "enable", "status"]))
        precondition(gate.complete(token, port: port) && gate.route?.path == path.kind)
    }
    precondition(gate.transition(to: nil) && gate.route == nil)
    _ = try worker.check(nil, token: gate.token)
    precondition(channel.events.last == "disable" && channel.events.filter { $0 == "launch" }.count == 1)
}

heldWorker()
revokeBeforeSystemCall(launch: true)
revokeBeforeSystemCall(launch: false)
independentSubscriptions()
removalWhilePublishing()
revokeWhileRemovingPeer(replace: false)
revokeWhileRemovingPeer(replace: true)
try recoverOnIdle()
print("Tor revocation OK")
