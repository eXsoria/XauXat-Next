import Foundation

/// Keep only the two encoded fields. The engine authenticates the envelope
/// against the currently unlocked account before it can affect a receiver.
struct XauPushEnvelope: Equatable, Sendable {
    let nonce: String
    let message: String

    init?(_ data: [AnyHashable: Any]) {
        guard let nonce = data["nonce"] as? String, nonce.utf8.count == 32,
              let message = data["message"] as? String, (1...4120).contains(message.utf8.count),
              Self.encoded(nonce), Self.encoded(message) else { return nil }
        self.nonce = nonce
        self.message = message
    }

    private static func encoded(_ value: String) -> Bool {
        value.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0)
                || [43, 45, 47, 61, 95].contains($0)
        }
    }
}

enum XauPushEvent: Sendable {
    case verification(XauPushChallenge)
    case notice(XauPushEnvelope)
    case checkMessages

    init?(_ userInfo: [AnyHashable: Any]) {
        guard let data = userInfo["notificationData"] as? [AnyHashable: Any] else { return nil }
        if let value = data["checkMessages"] {
            // NSNumber also bridges a numeric 1 to Bool. Require a JSON Boolean.
            guard let flag = value as? NSNumber, flag.boolValue,
                  String(cString: flag.objCType) == String(cString: NSNumber(value: true).objCType),
                  data["verification"] == nil, data["message"] == nil, data["nonce"] == nil else { return nil }
            self = .checkMessages
        } else if data["message"] != nil {
            guard data["verification"] == nil, let envelope = XauPushEnvelope(data) else { return nil }
            self = .notice(envelope)
        } else if let challenge = XauPushChallenge(userInfo) {
            self = .verification(challenge)
        } else {
            return nil
        }
    }
}

/// A lost notice cannot lose a message. The normal inbox poll still runs.
struct XauPushInbox {
    static let capacity = 16
    private(set) var envelopes: [XauPushEnvelope] = []

    mutating func append(_ notice: XauPushEnvelope) {
        guard !envelopes.contains(notice) else { return }
        if envelopes.count == Self.capacity { envelopes.removeFirst() }
        envelopes.append(notice)
    }

    mutating func consume(_ notice: XauPushEnvelope) {
        if envelopes.first == notice { envelopes.removeFirst() }
    }
}

/// Only encrypted APNs fields survive a cold launch or screen lock, in
/// memory. They cannot select a profile or authorize a network operation.
struct XauPendingVerification {
    private var value: XauPushChallenge?
    private var expiry: TimeInterval = 0

    mutating func receive(_ next: XauPushChallenge, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        value = next
        expiry = now + 300
    }

    func current(now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> XauPushChallenge? {
        now < expiry ? value : nil
    }

    mutating func consume(_ used: XauPushChallenge) {
        if used == value { value = nil }
    }
}

/// Match the original app's two bounded retries. Verification pushes can
/// take longer than a Tor reconnect, so don't reissue TNEW immediately.
struct XauPushRetries {
    private var attempts = 0

    mutating func next(waitingForApple: Bool = false) -> UInt64? {
        guard attempts < 2 else { return nil }
        defer { attempts += 1 }
        let seconds: UInt64 = waitingForApple ? (attempts == 0 ? 20 : 60) : (attempts == 0 ? 2 : 8)
        return seconds * 1_000_000_000
    }
}

struct XauNoticeRequest: Encodable, Sendable {
    let op = "ntf_notice"
    let nonce: String
    let message: String
    let contacts: [Int64]

    init?(_ notice: XauPushEnvelope, contacts: [Int64]) {
        guard (1...XauContactSlots.count).contains(contacts.count), Set(contacts).count == contacts.count,
              contacts.allSatisfy({ $0 > 0 }) else { return nil }
        self.nonce = notice.nonce
        self.message = notice.message
        self.contacts = contacts
    }

    func matches(in output: Data) -> Set<Int64>? {
        struct Reply: Decodable { let contacts: [Int64] }
        guard let result = try? JSONDecoder().decode(Reply.self, from: output) else { return nil }
        let matches = Set(result.contacts)
        guard matches.count == result.contacts.count, matches.isSubset(of: contacts) else { return nil }
        return matches
    }
}
