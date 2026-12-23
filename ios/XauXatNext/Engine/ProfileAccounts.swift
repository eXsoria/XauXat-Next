import Foundation

/// One atomic Keychain item. A single account retains its exact V1/V2
/// representation. Earlier clients cannot rewrite a pair as a single profile.
struct ProfileAccounts: Codable, Equatable, Sendable {
    enum Scope: Sendable { case primary, alternate }

    var primary: ProfilePINStorage
    var alternate: ProfilePINStorage?
    var paired: Bool { alternate != nil }

    var valid: Bool {
        guard primary.lock.valid else { return false }
        guard let alternate else { return true }
        return alternate.lock.valid && primary.lock.salt != alternate.lock.salt
            && primary.lock.biometric == nil && alternate.lock.biometric == nil
    }

    private struct Pair: Codable {
        let primary: ProfilePINStorage
        let alternate: ProfilePINStorage
    }
    private enum CodingKeys: String, CodingKey { case profilesV3, profileV2, salt, sealed }

    init(primary: ProfilePINStorage, alternate: ProfilePINStorage? = nil) {
        self.primary = primary
        self.alternate = alternate
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        if fields.contains(.profilesV3) {
            guard !fields.contains(.profileV2), !fields.contains(.salt), !fields.contains(.sealed) else {
                throw DecodingError.dataCorruptedError(forKey: .profilesV3, in: fields,
                                                       debugDescription: "Ambiguous account format")
            }
            let pair = try fields.decode(Pair.self, forKey: .profilesV3)
            primary = pair.primary
            alternate = pair.alternate
        } else {
            primary = try ProfilePINStorage(from: decoder)
            alternate = nil
        }
        guard valid else {
            throw DecodingError.dataCorruptedError(forKey: .profilesV3, in: fields,
                                                   debugDescription: "Invalid account state")
        }
    }

    func encode(to encoder: Encoder) throws {
        if let alternate {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encode(Pair(primary: primary, alternate: alternate), forKey: .profilesV3)
        } else {
            try primary.encode(to: encoder)
        }
    }

    func record(for scope: Scope) -> ProfilePINStorage? {
        scope == .primary ? primary : alternate
    }

    /// App unlock has a single challenge. An in-app owner check tries only
    /// the authenticated environment. A known PIN must never refill attempts
    /// for the other environment, including across relaunch.
    mutating func status(at now: PINClock, for target: Scope?) -> (PINStatus, ProfilePINRecord.Delay?) {
        let main = primary.lock.status(at: now)
        let other = alternate?.lock.status(at: now)
        if let other, target == .alternate ||
            (target == nil && (alternate?.lock.attempts ?? 0) > primary.lock.attempts) {
            return (other, alternate?.lock.delay)
        }
        if target == nil, case let .waiting(a) = main, case let .waiting(b) = other, b > a {
            return (.waiting(b), alternate?.lock.delay)
        }
        return (main, primary.lock.delay)
    }

    mutating func reserve(at now: PINClock, for target: Scope?) -> PINStatus? {
        guard !status(at: now, for: target).0.blocked, target != .alternate || paired else { return nil }
        if target != .alternate { _ = primary.lock.reserve(at: now) }
        if target != .primary { _ = alternate?.lock.reserve(at: now) }
        return status(at: now, for: target).0
    }

    /// Called on the value from immediately before the reservation. Restore
    /// the other profile's original counter, salt and encrypted contents.
    mutating func succeeded(_ scope: Scope) {
        guard let record = record(for: scope) else { return }
        let lock = ProfilePINRecord(salt: record.lock.salt, sealed: record.lock.sealed,
                                    biometric: record.lock.biometric)
        if scope == .primary { primary.lock = lock }
        else { alternate?.lock = lock }
    }
}
