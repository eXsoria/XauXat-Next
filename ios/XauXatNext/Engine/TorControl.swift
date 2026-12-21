import Darwin
import Foundation
import TorRuntime

enum TorFailure: Error {
    case unavailable
}

enum TorControlReply {
    // Only the two values requested in this order on our private socket.
    // Additional listeners, incomplete replies and event injection fail closed.
    static func port(_ bytes: [UInt8]) throws -> UInt16? {
        guard let response = String(bytes: bytes, encoding: .ascii) else { throw TorFailure.unavailable }
        let rows = response.components(separatedBy: "\r\n")
        guard rows.count == 4, rows[2] == "250 OK", rows[3].isEmpty,
              rows[0] == "250-status/circuit-established=1" ||
              rows[0] == "250-status/circuit-established=0" else {
            throw TorFailure.unavailable
        }
        let prefix = "250-net/listeners/socks=\"127.0.0.1:"
        guard rows[1].hasPrefix(prefix), rows[1].hasSuffix("\"") else {
            throw TorFailure.unavailable
        }
        let raw = rows[1].dropFirst(prefix.count).dropLast()
        guard let port = UInt16(raw), port > 1, String(port) == raw else {
            throw TorFailure.unavailable
        }
        return rows[0].hasSuffix("=1") ? port : nil
    }
}

// Access exclusively on EmbeddedTor.worker. All control I/O is bounded.
// Do not expose the control descriptor, directory, replies or Tor logs.
final class TorControl {
    static var provider: String? {
        guard let value = xau_tor_version() else { return nil }
        return String(validatingUTF8: value)
    }

    private var socket: Int32 = -1
    private var terminal = false
    private var activePath: TorPath?

    func check(_ path: TorPath?) throws -> UInt16? {
        guard !terminal else { throw TorFailure.unavailable }
        do {
            guard let path else {
                if activePath != nil {
                    try configure("DisableNetwork=1")
                    activePath = nil
                }
                return nil
            }
            if socket < 0 { try launch() }
            if activePath != path {
                try configure("ClientUseIPv4=\(path.ipv4 ? 1 : 0) ClientUseIPv6=\(path.ipv6 ? 1 : 0) DisableNetwork=0")
                activePath = path
            }
            let reply = try command("GETINFO status/circuit-established net/listeners/socks")
            return try TorControlReply.port(reply)
        } catch {
            // Closing the owning controller ends Tor. Never launch twice.
            if socket >= 0 {
                terminal = true
                Darwin.close(socket)
                socket = -1
            }
            throw TorFailure.unavailable
        }
    }

    private func launch() throws {
        let fm = FileManager.default
        var root = try fm.url(for: .applicationSupportDirectory, in: .userDomainMask,
                              appropriateFor: nil, create: true)
            .appendingPathComponent("EmbeddedTor", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true, attributes: [
            .protectionKey: FileProtectionType.complete, .posixPermissions: 0o700
        ])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try root.setResourceValues(values)
        socket = root.path.withCString { xau_tor_start($0) }
        guard socket >= 0 else {
            terminal = true
            throw TorFailure.unavailable
        }
        var yes: Int32 = 1
        guard setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size)) == 0,
              fcntl(socket, F_SETFL, O_NONBLOCK) == 0 else { throw TorFailure.unavailable }
    }

    private func configure(_ options: String) throws {
        guard try command("SETCONF " + options) == Array("250 OK\r\n".utf8) else {
            throw TorFailure.unavailable
        }
    }

    private func command(_ text: String) throws -> [UInt8] {
        let end = ProcessInfo.processInfo.systemUptime + 5
        func wait(_ events: Int16) throws {
            var fd = pollfd(fd: socket, events: events, revents: 0)
            let ms = (end - ProcessInfo.processInfo.systemUptime) * 1000
            guard ms > 0, Darwin.poll(&fd, 1, Int32(ms.rounded(.up))) == 1,
                  fd.revents == events else { throw TorFailure.unavailable }
        }
        let request = Array((text + "\r\n").utf8)
        try wait(Int16(POLLOUT))
        let sent = request.withUnsafeBytes { Darwin.write(socket, $0.baseAddress, $0.count) }
        guard sent == request.count else { throw TorFailure.unavailable }
        let done = Array("250 OK\r\n".utf8)
        var reply: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 256)
        while reply.count < 1024 {
            try wait(Int16(POLLIN))
            let n = chunk.withUnsafeMutableBytes { Darwin.read(socket, $0.baseAddress, $0.count) }
            guard n > 0 else { throw TorFailure.unavailable }
            reply.append(contentsOf: chunk.prefix(n))
            if reply.suffix(done.count).elementsEqual(done) { return reply }
            if reply.count >= 3, !reply.starts(with: "250".utf8) { break }
        }
        throw TorFailure.unavailable
    }
}
