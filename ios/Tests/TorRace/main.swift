// Standalone test of the production worker. No Tor binary or network access.
import Foundation
import Dispatch

final class RecordingChannel: TorChannel {
    var events: [String] = []
    var beforeLaunch: (() -> Void)?
    var beforeWrite: (() -> Void)?

    func launch(_ token: TorPermit) throws {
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
        return 49000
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

heldWorker()
revokeBeforeSystemCall(launch: true)
revokeBeforeSystemCall(launch: false)
print("Tor revocation OK")
