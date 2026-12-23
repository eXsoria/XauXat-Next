// Wire fields of XauXat 370, KeyChain.swift. See ios/NOTICE.md.
import Foundation

enum XauInvitePermissions: String, Codable, Hashable, Sendable {
    case both, messages, calls
    var canMessage: Bool { self != .calls }
    var canCall: Bool { self != .messages }
    var label: String {
        switch self {
        case .both: return "Mensagens e chamadas de áudio"
        case .messages: return "Apenas mensagens"
        case .calls: return "Apenas chamadas de áudio"
        }
    }

    static func checked(messages: Bool, calls: Bool) -> Self? {
        if messages { return calls ? .both : .messages }
        return calls ? .calls : nil
    }
}

/// A QR or pasted URL only selects a local challenge. No recipient is
/// contacted until the decrypted, signed invitation is separately approved.
struct XauInviteGuard: Identifiable, Sendable {
    enum Failure: Error, Equatable, Sendable {
        case malformed, expired, code, unavailable, later(Int)
    }

    static let prefix = "https://xauxat.app/group-access?xau_group="
    static let rounds = 310_000
    static let algorithm = "pbkdf2-sha256"
    static let alphabet = Array("23456789ABCDEFGHJKLMNPQRSTUVWXYZ")

    struct Envelope: Codable, Sendable {
        let version: Int
        let kdf: String
        let iterations: Int
        let salt: Data
        let sealedLink: Data

        var header: Data {
            Data("xauxat.group-access|v\(version)|pbkdf2-sha256|310000|chacha20-poly1305".utf8)
        }

        func link() throws -> String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.withoutEscapingSlashes, .sortedKeys]
            let text = XauInviteGuard.prefix + XauInviteGuard.base64(try encoder.encode(self))
            guard text.utf8.count <= 16_384 else { throw Failure.malformed }
            return text
        }
    }

    struct Payload: Codable, Sendable {
        let link: String
        let expiresAt: Int64?
    }

    struct Outbound: Equatable, Sendable {
        let owner: UUID
        let position: Int
        let material: String
        let expiresAt: Int64?
        var access: XauInvitePermissions = .both
        var requiresCode = true

        func check(now: Date = Date()) throws {
            guard position > 0, material.hasPrefix("simplex:/i#"), material.utf8.count <= 256,
                  !material.contains("?xau_invite=") else { throw Failure.malformed }
            if let expiresAt, now.timeIntervalSince1970 >= Double(expiresAt) { throw Failure.expired }
        }
    }

    struct Share: Sendable {
        let link: String
    }

    struct Draft: Identifiable {
        let id = UUID()
        let owner: UUID
        let code: String
    }

    static func displayCode(_ entropy: [UInt8]) throws -> String {
        guard entropy.count == 12, alphabet.count == 32 else { throw Failure.unavailable }
        let symbols = entropy.map { alphabet[Int($0 & 31)] }
        return stride(from: 0, to: 12, by: 4).map { String(symbols[$0..<($0 + 4)]) }.joined(separator: "-")
    }

    static func shortIdentity(_ input: String) -> String? {
        guard let mark = input.range(of: "/i#"), input.utf8.count <= 16_384 else { return nil }
        let parts = input[mark.upperBound...].prefix { $0 != "?" }.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return parts.map { String($0.prefix { $0 != "=" }) }.joined(separator: "/")
    }

    struct Attempts: Codable, Sendable {
        private(set) var failures = 0
        private(set) var blockedUntil = Date.distantPast
        private(set) var expired = false

        mutating func reserve(at now: Date) throws -> Int {
            guard !expired else { throw Failure.expired }
            guard (0...7).contains(failures), blockedUntil.timeIntervalSince1970.isFinite else {
                throw Failure.unavailable
            }
            if blockedUntil > now {
                throw Failure.later(Int(min(60, ceil(blockedUntil.timeIntervalSince(now)))))
            }
            let delay = min(60, 1 << failures)
            failures = min(7, failures + 1)
            blockedUntil = now.addingTimeInterval(Double(delay))
            return delay
        }

        mutating func expire() { expired = true }
    }

    let id = UUID()
    let owner: UUID
    let envelope: Envelope

    init(_ raw: String, owner: UUID) throws {
        guard raw.utf8.count <= 16_384, raw.hasPrefix(Self.prefix) else { throw Failure.malformed }
        let text = String(raw.dropFirst(Self.prefix.count))
        var bytes = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        bytes += String(repeating: "=", count: (4 - text.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: bytes), Self.base64(data) == text,
              let value = try? JSONDecoder().decode(Envelope.self, from: data),
              (1...2).contains(value.version), value.kdf == Self.algorithm, value.iterations == Self.rounds,
              value.salt.count == 16, value.sealedLink.count > 28 else { throw Failure.malformed }
        self.owner = owner
        self.envelope = value
    }

    private static func base64(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func normalize(_ raw: String) throws -> String {
        guard raw.utf8.count <= 64,
              raw.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == " ") })
        else { throw Failure.code }
        let result = raw.uppercased().filter { $0.isLetter || $0.isNumber }
        guard result.utf8.count == 12 else { throw Failure.code }
        return result
    }

    func payload(_ clear: Data, now: Date) throws -> Payload {
        let payload: Payload
        if envelope.version == 1, let plain = String(data: clear, encoding: .utf8) {
            payload = Payload(link: plain, expiresAt: nil)
        } else if envelope.version == 2, let value = try? JSONDecoder().decode(Payload.self, from: clear) {
            payload = value
        } else { throw Failure.malformed }
        if let end = payload.expiresAt {
            guard end <= 253_402_300_799 else { throw Failure.malformed }
            guard Double(end) > now.timeIntervalSince1970 else { throw Failure.expired }
        }
        guard !payload.link.isEmpty, !payload.link.hasPrefix(Self.prefix) else { throw Failure.malformed }
        return payload
    }
}
