import Foundation

enum XauPushMode: String, Codable, Sendable {
    case off, instant, periodic
}

/// Opt-in is part of the sealed account. A changed operator or APNs
/// environment needs fresh consent before a device token can be shared.
struct XauPushIntent: Equatable, Codable, Sendable {
    let mode: XauPushMode
    let scope: Data
}

struct XauPushConfiguration: Sendable {
    struct Server: Encodable, Sendable {
        let onion: String
        let pin: String
        let port: UInt16
    }

    let server: Server
    let provider: String

    static var bundled: Self? {
        let bundle = Bundle.main
        guard let address = bundle.object(forInfoDictionaryKey: "XauXatNotificationServerBase64") as? String,
              let environment = bundle.object(forInfoDictionaryKey: "XauPushEnvironment") as? String else { return nil }
        return Self(address, provider: environment)
    }

    /// Accept the 370's dual-host URI, retaining only its onion destination.
    init?(_ encoded: String, provider: String) {
        guard ["development", "production"].contains(provider), encoded.utf8.count <= 4096,
              let bytes = Data(base64Encoded: encoded), let raw = String(data: bytes, encoding: .utf8),
              raw.hasPrefix("ntf://") else { return nil }
        let parts = raw.dropFirst(6).split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].contains("+"), !parts[0].contains("/") else { return nil }
        var pin = String(parts[0])
        if pin.utf8.count == 43 { pin += "=" }
        let base64 = pin.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        guard let digest = Data(base64Encoded: base64), digest.count == 32, digest.contains(where: { $0 != 0 }),
              digest.base64EncodedString() == base64 else { return nil }
        let pair = parts[1].split(separator: ":", omittingEmptySubsequences: false)
        guard (1...2).contains(pair.count),
              let port = UInt16(pair.count == 2 ? String(pair[1]) : "443"), port > 0 else { return nil }
        let hosts = pair[0].split(separator: ",", omittingEmptySubsequences: false)
        let onions = hosts.filter { $0.hasSuffix(".onion") }
        guard (1...2).contains(hosts.count), hosts.allSatisfy({ host in
            !host.isEmpty && host.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 46 }
        }), onions.count == 1, let onion = onions.first, onion.utf8.count == 62,
              onion.utf8.prefix(56).allSatisfy({ (97...122).contains($0) || (50...55).contains($0) }) else { return nil }
        self.provider = provider
        server = Server(onion: String(onion), pin: pin, port: port)
    }
}

struct XauPushStatus: Decodable, Equatable, Sendable {
    enum State: String, Decodable, Sendable { case off, registering, verifying, active, deleting, invalid }
    let mode: XauPushMode
    let state: State
    let available: Bool
    let subscriptions: Int
    let unconfirmed: Bool?
}

struct XauPushChallenge: Equatable, Sendable {
    let nonce: String
    let verification: String

    init?(_ userInfo: [AnyHashable: Any]) {
        // The reference envelope has a 24-byte nonce and up to 3,088
        // encrypted bytes. Forward the original encoding for engine validation.
        guard let data = userInfo["notificationData"] as? [AnyHashable: Any],
              let nonce = data["nonce"] as? String, nonce.utf8.count == 32,
              let verification = data["verification"] as? String, (1...4120).contains(verification.utf8.count)
        else { return nil }
        self.nonce = nonce
        self.verification = verification
    }
}

struct XauPushCommand: Encodable, Sendable {
    let op: String
    var mode: XauPushMode?
    var device: String?
    var provider: String?
    var nonce: String?
    var verification: String?
    var contact: Int64?
    var enabled: Bool?

    static func hex(_ token: Data) -> String {
        token.map { String(format: "%02x", $0) }.joined()
    }
}
