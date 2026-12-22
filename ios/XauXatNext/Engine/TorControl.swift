import Darwin
import Foundation
import TorRuntime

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
final class TorControl: TorChannel {
    static var provider: String? {
        guard let value = xau_tor_version() else { return nil }
        return String(validatingUTF8: value)
    }

    private var socket: Int32 = -1

    func finish() {
        if socket >= 0 { Darwin.close(socket) }
        socket = -1
    }

    private func prepareDirectory() throws -> URL {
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
        return root
    }

    func launch(_ token: TorPermit) throws {
        let root: URL
        do { root = try prepareDirectory() }
        catch { throw TorFailure.preparing }
        socket = try root.path.withCString { path in try token.perform { xau_tor_start(path) } }
        guard socket >= 0 else { throw TorFailure.unavailable }
        var yes: Int32 = 1
        guard setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size)) == 0,
              fcntl(socket, F_SETFL, O_NONBLOCK) == 0 else { throw TorFailure.unavailable }
    }

    func status(_ token: TorPermit) throws -> UInt16? {
        try TorControlReply.port(command("GETINFO status/circuit-established net/listeners/socks", token: token))
    }

    func configure(_ options: String, token: TorPermit?) throws {
        guard token != nil || options == "DisableNetwork=1" else { throw TorFailure.unavailable }
        guard try command("SETCONF " + options, token: token) == Array("250 OK\r\n".utf8) else {
            throw TorFailure.unavailable
        }
    }

    private func command(_ text: String, token: TorPermit?) throws -> [UInt8] {
        let end = ProcessInfo.processInfo.systemUptime + 5
        func wait(_ events: Int16) throws {
            var fd = pollfd(fd: socket, events: events, revents: 0)
            while true {
                let ms = (end - ProcessInfo.processInfo.systemUptime) * 1000
                guard ms > 0 else { throw TorFailure.unavailable }
                let count = Darwin.poll(&fd, 1, Int32(ms.rounded(.up)))
                if count < 0 && errno == EINTR { continue }
                guard count == 1, fd.revents == events else { throw TorFailure.unavailable }
                return
            }
        }
        let request = Array((text + "\r\n").utf8)
        try wait(Int16(POLLOUT))
        let sent = try request.withUnsafeBytes { bytes -> Int in
            // Hold the permit only across a non-blocking write, never poll or
            // read. A suspended generation cannot send DisableNetwork=0.
            if let token {
                return try token.perform { Darwin.write(socket, bytes.baseAddress, bytes.count) }
            }
            return Darwin.write(socket, bytes.baseAddress, bytes.count)
        }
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
