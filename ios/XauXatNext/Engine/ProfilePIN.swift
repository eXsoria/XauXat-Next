import Foundation
#if canImport(Darwin)
import Darwin
#endif

// Keep the clock injectable for deterministic suspension and reboot tests.
struct PINClock: Sendable {
    let wall: Date
    let elapsed: TimeInterval

    #if canImport(Darwin)
    static var now: Self {
        // Continue through sleep without depending on changes to the wall clock.
        let ticks = clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)
        return Self(wall: Date(), elapsed: Double(ticks) / 1_000_000_000)
    }
    #endif
}

enum PINStatus: Equatable, Sendable {
    case ready, retry(Int), waiting(Int)

    var blocked: Bool {
        if case .waiting = self { return true }
        return false
    }

    var message: String? {
        switch self {
        case .ready: return nil
        case .retry(1): return "PIN incorreto. Resta uma tentativa."
        case let .retry(count): return "PIN incorreto. Restam \(count) tentativas."
        case let .waiting(seconds):
            let time = String(format: "%02d:%02d", seconds / 60, seconds % 60)
            return "Demasiadas tentativas. Aguarda \(time) antes de voltares a tentar."
        }
    }
}

// The wrapped profile key needs a separate biometric Keychain item. This
// envelope alone cannot grant access. Older profiles have no such binding.
struct ProfileBiometricBinding: Codable, Equatable, Sendable {
    let id: UUID
    let wrapped: Data
}

// Only the app account changes format. Separate vault and conversation
// PINs still use ProfilePINRecord directly. A build which only knows the
// old schema must stop before reserving an attempt or resaving a v2 item.
struct ProfilePINStorage: Codable, Equatable, Sendable {
    var lock: ProfilePINRecord
    let rotated: Bool
    let identities: Bool

    private enum CodingKeys: String, CodingKey { case identitiesV5, profileV2, salt, sealed }

    init(lock: ProfilePINRecord, rotated: Bool, identities: Bool = false) {
        self.lock = lock
        self.rotated = rotated || identities
        self.identities = identities
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        identities = fields.contains(.identitiesV5)
        rotated = identities || fields.contains(.profileV2)
        if rotated {
            guard !(identities && fields.contains(.profileV2)), !fields.contains(.salt), !fields.contains(.sealed) else {
                throw DecodingError.dataCorruptedError(forKey: .profileV2, in: fields,
                                                       debugDescription: "Ambiguous profile format")
            }
            lock = try fields.decode(ProfilePINRecord.self, forKey: identities ? .identitiesV5 : .profileV2)
        } else {
            lock = try ProfilePINRecord(from: decoder)
        }
    }

    func encode(to encoder: Encoder) throws {
        if rotated {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encode(lock, forKey: identities ? .identitiesV5 : .profileV2)
        } else {
            try lock.encode(to: encoder)
        }
    }
}

// Keep the Keychain envelope and sealed profile used by earlier builds.
// The absence of a delay on a locked profile means a legacy delay.
struct ProfilePINRecord: Codable, Equatable, Sendable {
    static let limit = 3
    static let duration: TimeInterval = 3600

    struct Delay: Codable, Equatable, Sendable {
        let start: TimeInterval
        let length: TimeInterval

        func remaining(at now: PINClock) -> TimeInterval {
            max(0, length - max(0, now.elapsed - start))
        }
    }

    let salt: Data
    let sealed: Data
    var biometric: ProfileBiometricBinding?
    private(set) var attempts = 0
    private(set) var nextAttempt = Date.distantPast
    private(set) var delay: Delay?

    var valid: Bool {
        guard salt.count == 16, (0...12).contains(attempts), nextAttempt.timeIntervalSince1970.isFinite else {
            return false
        }
        if attempts < Self.limit { return delay == nil && nextAttempt == .distantPast }
        guard nextAttempt != .distantPast else { return false }
        guard let delay else { return true }
        return attempts == Self.limit && delay.start.isFinite && delay.start >= 0 &&
            delay.length > 0 && delay.length <= Self.duration
    }

    // Call before verification and when showing a challenge. Persist changes
    // on expiry and on migration, even if the user leaves without trying.
    mutating func status(at now: PINClock) -> PINStatus {
        if attempts < Self.limit {
            return attempts == 0 ? .ready : .retry(Self.limit - attempts)
        }
        let left: TimeInterval
        if let delay, now.elapsed >= delay.start {
            left = delay.remaining(at: now)
        } else {
            // Legacy profile or observed reboot. Anchor the outstanding interval
            // once on the current clock so later wall changes cannot shorten it.
            left = min(delay?.length ?? Self.duration, nextAttempt.timeIntervalSince(now.wall))
            if left > 0 { setDelay(left, at: now) }
        }
        if left > 0 { return .waiting(Int(ceil(left))) }
        self = Self(salt: salt, sealed: sealed, biometric: biometric)
        return .ready
    }

    // A successful biometric check must never replenish PIN attempts.
    // Once a wrong PIN is entered, require the PIN until the counter resets.
    var biometricAvailable: Bool { valid && attempts == 0 && biometric != nil }

    // A nil result forbids verification. A third *candidate* is still allowed
    // to succeed, but its failure state must reach the Keychain first.
    mutating func reserve(at now: PINClock) -> PINStatus? {
        guard !status(at: now).blocked else { return nil }
        attempts += 1
        if attempts == Self.limit { setDelay(Self.duration, at: now) }
        return status(at: now)
    }

    private mutating func setDelay(_ length: TimeInterval, at now: PINClock) {
        attempts = Self.limit
        nextAttempt = now.wall.addingTimeInterval(length)
        delay = Delay(start: now.elapsed, length: length)
    }
}
