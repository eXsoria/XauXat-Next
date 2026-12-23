import Foundation

/// One atomic Keychain item. A single account retains its exact V1/V2
/// representation. Earlier clients cannot rewrite a pair as a single profile.
struct ProfileAccounts: Codable, Equatable, Sendable {
    enum Scope: Sendable { case primary, alternate }

    var primary: ProfilePINStorage
    var alternate: ProfilePINStorage?
    var paused = false
    // Only the primary environment moves. Its original sealed data remains
    // on this installation, but its PIN can only reopen the saved handoff.
    var transfer: XauBackupReceipt?
    var paired: Bool { alternate != nil }
    // No PIN or primary unlock key is held by the emergency credential.
    // The setup and recovery states are mutually exclusive.
    struct Duress: Codable, Equatable, Sendable {
        let salt: Data
        let sealed: Data
    }

    struct Retirement: Codable, Equatable, Sendable {
        let owners: [UUID]
        let preserved: [UUID]
        let replacement: UUID

        var valid: Bool {
            let all = owners + preserved + [replacement]
            return !owners.isEmpty && !preserved.isEmpty && Set(all).count == all.count
        }
    }

    var duress: Duress?
    var retirement: Retirement?

    func emergencyCredential(for target: Scope?, explicitUnlock: Bool, matched: Bool) -> Duress? {
        guard target == nil, explicitUnlock, !matched, valid else { return nil }
        return duress
    }

    var valid: Bool {
        guard primary.lock.valid, transfer.map({ $0.digest.count == 32 && !paused }) ?? true else { return false }
        if duress != nil || retirement != nil {
            guard paired, !paused, transfer == nil, (duress != nil) != (retirement != nil),
                  retirement?.valid != false else { return false }
            if let duress {
                guard duress.salt.count == 16, duress.sealed.count > 28, duress.salt != primary.lock.salt,
                      duress.salt != alternate?.lock.salt else { return false }
            }
        }
        guard let alternate else { return !paused }
        return alternate.lock.valid && primary.lock.salt != alternate.lock.salt
            && primary.lock.biometric == nil && alternate.lock.biometric == nil
    }

    private struct Pair: Codable {
        let primary: ProfilePINStorage
        let alternate: ProfilePINStorage
    }
    // Older builds must refuse suspended and transferred environments.
    private struct Transferred: Codable {
        let receipt: XauBackupReceipt
        let primary: ProfilePINStorage
        let alternate: ProfilePINStorage?
    }

    private struct Guarded: Codable {
        let primary: ProfilePINStorage
        let alternate: ProfilePINStorage
        let duress: Duress?
        let retirement: Retirement?
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case guardedV7, transferredV6, pausedProfilesV4, profilesV3, identitiesV5, profileV2, salt, sealed
    }

    init(primary: ProfilePINStorage, alternate: ProfilePINStorage? = nil) {
        self.primary = primary
        self.alternate = alternate
    }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        paused = fields.contains(.pausedProfilesV4)
        if fields.contains(.guardedV7) {
            let stored = try fields.decode(Guarded.self, forKey: .guardedV7)
            guard fields.allKeys.count == 1, stored.duress != nil || stored.retirement != nil else {
                throw DecodingError.dataCorruptedError(forKey: .guardedV7, in: fields,
                                                       debugDescription: "Invalid guarded state")
            }
            primary = stored.primary
            alternate = stored.alternate
            duress = stored.duress
            retirement = stored.retirement
        } else if fields.contains(.transferredV6) {
            guard fields.allKeys.count == 1 else {
                throw DecodingError.dataCorruptedError(forKey: .transferredV6, in: fields,
                                                       debugDescription: "Ambiguous transfer state")
            }
            let moved = try fields.decode(Transferred.self, forKey: .transferredV6)
            primary = moved.primary
            alternate = moved.alternate
            transfer = moved.receipt
        } else if paused || fields.contains(.profilesV3) {
            guard !(paused && fields.contains(.profilesV3)), !fields.contains(.profileV2), !fields.contains(.identitiesV5),
                  !fields.contains(.salt), !fields.contains(.sealed) else {
                throw DecodingError.dataCorruptedError(forKey: .profilesV3, in: fields,
                                                       debugDescription: "Ambiguous account format")
            }
            let pair = try fields.decode(Pair.self, forKey: paused ? .pausedProfilesV4 : .profilesV3)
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
        guard valid else {
            throw EncodingError.invalidValue("profile", .init(codingPath: encoder.codingPath,
                                                         debugDescription: "Invalid account state"))
        }
        if let alternate, duress != nil || retirement != nil {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encode(Guarded(primary: primary, alternate: alternate, duress: duress,
                                      retirement: retirement), forKey: .guardedV7)
        } else if let transfer {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encode(Transferred(receipt: transfer, primary: primary, alternate: alternate),
                              forKey: .transferredV6)
        } else if let alternate {
            var fields = encoder.container(keyedBy: CodingKeys.self)
            try fields.encode(Pair(primary: primary, alternate: alternate),
                              forKey: paused ? .pausedProfilesV4 : .profilesV3)
        } else {
            try primary.encode(to: encoder)
        }
    }

    func record(for scope: Scope) -> ProfilePINStorage? {
        scope == .primary ? primary : alternate
    }

    // nil means ordinary login. An explicit alternate request while paused
    // is reserved for the owner's authenticated management session.
    func candidates(for target: Scope?) -> [Scope] {
        if let target { return record(for: target) != nil ? [target] : [] }
        return paired && !paused ? [.primary, .alternate] : [.primary]
    }

    /// App unlock has a single challenge. An in-app owner check tries only
    /// the authenticated environment. A known PIN must never refill attempts
    /// for the other environment, including across relaunch.
    mutating func status(at now: PINClock, for target: Scope?) -> (PINStatus, ProfilePINRecord.Delay?) {
        let main = primary.lock.status(at: now)
        guard candidates(for: target).contains(.alternate) else { return (main, primary.lock.delay) }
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
        for candidate in candidates(for: target) {
            switch candidate {
            case .primary: _ = primary.lock.reserve(at: now)
            case .alternate: _ = alternate?.lock.reserve(at: now)
            }
        }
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
