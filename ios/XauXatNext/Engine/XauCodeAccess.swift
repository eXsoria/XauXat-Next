import CryptoKit
import Foundation
import Security

enum XauCodeStatus: Equatable, Sendable {
    case ready(remaining: Int?)
    case rejected(remaining: Int?)
    case exhausted
    case destroyed

    var remaining: Int? {
        switch self {
        case .ready(let value), .rejected(let value): return value
        case .exhausted, .destroyed: return 0
        }
    }

    var canUnlock: Bool { remaining != 0 }
}

enum XauCodeError: Error, Equatable, Sendable {
    case invalidCode, invalidEnvelope, tooLarge, unavailable, denied(XauCodeStatus)
}

/// One local counter per profile and canonical envelope. The policy comes
/// from the envelope. Neither the credential nor the plaintext is persisted.
struct XauCodeAttempts: Codable, Equatable, Sendable {
    private(set) var count: UInt32 = 0

    func status(limit: Int?, destroy: Bool) -> XauCodeStatus {
        if let limit, Int(count) >= limit { return destroy ? .destroyed : .exhausted }
        let left = limit.map { $0 - Int(count) }
        return count == 0 ? .ready(remaining: left) : .rejected(remaining: left)
    }

    mutating func reserve(limit: Int?, destroy: Bool) throws -> XauCodeStatus {
        let before = status(limit: limit, destroy: destroy)
        guard before.canUnlock else { throw XauCodeError.denied(before) }
        if count < .max { count += 1 }
        return status(limit: limit, destroy: destroy)
    }
}

/// No suspension points between reading, reserving and authenticating. The
/// same envelope shown in two views must share its durable attempt budget.
actor XauCodeAccess {
    static let shared = XauCodeAccess()
    private init() {}

    struct Attempt {
        let code: String
        fileprivate init(_ normalized: String) { code = normalized }
    }

    private func query(_ envelope: XauCodeEnvelope, _ owner: UUID) throws -> [String: Any] {
        var digest = SHA256()
        digest.update(data: Data(owner.uuidString.utf8))
        digest.update(data: try envelope.encoded())
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: Data(digest.finalize()).base64EncodedString(),
            kSecAttrService as String: "pt.exsoria.xauxat.next.content-attempts.v1",
            kSecAttrSynchronizable as String: false
        ]
    }

    private func read(_ query: [String: Any]) throws -> XauCodeAttempts {
        var lookup = query
        lookup[kSecReturnData as String] = true
        var item: CFTypeRef?
        let result = SecItemCopyMatching(lookup as CFDictionary, &item)
        if result == errSecItemNotFound { return XauCodeAttempts() }
        guard result == errSecSuccess, let bytes = item as? Data,
              let record = try? JSONDecoder().decode(XauCodeAttempts.self, from: bytes),
              record.count > 0 else { throw XauCodeError.unavailable }
        return record
    }

    private func save(_ attempt: XauCodeAttempts, for query: [String: Any], owner: UUID, creating: Bool) throws {
        let bytes = try JSONEncoder().encode(attempt)
        let tag = XauBackupKeychain.tag(owner)
        let result: OSStatus
        if creating {
            var item = query
            item[kSecValueData as String] = bytes
            item[kSecAttrGeneric as String] = tag
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            result = SecItemAdd(item as CFDictionary, nil)
        } else {
            result = SecItemUpdate(query as CFDictionary, [kSecValueData as String: bytes,
                                                           kSecAttrGeneric as String: tag] as CFDictionary)
        }
        guard result == errSecSuccess else { throw XauCodeError.unavailable }
    }

    func status(_ envelope: XauCodeEnvelope, owner: UUID) throws -> XauCodeStatus {
        try read(query(envelope, owner)).status(limit: envelope.maxAttempts, destroy: envelope.destroyAfterMaxAttempts)
    }

    func unlock(_ envelope: XauCodeEnvelope, code: String, owner: UUID,
                permit: ProfilePermit) throws -> XauCodePayload {
        try permit.check()
        try Task.checkCancellation()
        let attempt = Attempt(try XauCodeEnvelope.normalized(code))
        let lookup = try query(envelope, owner)
        var record = try read(lookup)
        let creating = record.count == 0
        let failure = try record.reserve(limit: envelope.maxAttempts, destroy: envelope.destroyAfterMaxAttempts)
        try permit.check()
        try Task.checkCancellation()
        try save(record, for: lookup, owner: owner, creating: creating)
        let payload: XauCodePayload
        do {
            payload = try envelope.open(attempt)
        } catch let error as XauCodeError {
            throw error
        } catch {
            // A mismatch leaves the already committed reservation in place.
            throw XauCodeError.denied(failure)
        }
        // A successful check resets the counter, but only a live presentation
        // may receive the content. Re-check after the Keychain work and KDF.
        guard SecItemDelete(lookup as CFDictionary) == errSecSuccess else { throw XauCodeError.unavailable }
        try permit.check()
        try Task.checkCancellation()
        return payload
    }
}
