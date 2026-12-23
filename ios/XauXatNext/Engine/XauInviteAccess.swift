// Invitation protection used by XauXat 370 (KeyChain.swift).
// Apple primitives, distinct domain from code-locked messages. See ios/NOTICE.md.
import CommonCrypto
import CryptoKit
import Foundation
import Security

actor XauInviteAccess {
    static let shared = XauInviteAccess()
    private init() {}
    private typealias Failure = XauInviteGuard.Failure
    private typealias Attempts = XauInviteGuard.Attempts

    private func key(_ normalized: String, salt: Data) throws -> SymmetricKey {
        guard salt.count == 16 else { throw Failure.malformed }
        var bytes = [UInt8](repeating: 0, count: 32)
        defer { _ = bytes.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        let status = salt.withUnsafeBytes { source in
            normalized.withCString { chars in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), chars, normalized.utf8.count,
                                     source.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                     CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                                     UInt32(XauInviteGuard.rounds), &bytes, 32)
            }
        }
        guard status == kCCSuccess else { throw Failure.unavailable }
        return SymmetricKey(data: bytes)
    }

    /// The domain, account and encrypted bytes identify this challenge.
    /// Reformatting the JSON must not grant a new attempt.
    private func query(_ request: XauInviteGuard) -> [String: Any] {
        var hash = SHA256()
        hash.update(data: Data("xauxat.next.invite-attempts.v1/\(request.owner)/".utf8))
        hash.update(data: request.envelope.salt)
        hash.update(data: request.envelope.sealedLink)
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: Data(hash.finalize()).base64EncodedString(),
            kSecAttrService as String: "pt.exsoria.xauxat.next.content-attempts.v1",
            kSecAttrSynchronizable as String: false
        ]
    }

    private func read(_ query: [String: Any]) throws -> Attempts? {
        var lookup = query
        lookup[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = item as? Data,
              let value = try? JSONDecoder().decode(Attempts.self, from: bytes)
        else { throw Failure.unavailable }
        return value
    }

    private func save(_ value: Attempts, _ query: [String: Any], owner: UUID, creating: Bool) throws {
        let data = try JSONEncoder().encode(value)
        let attributes: [String: Any] = [
            kSecAttrGeneric as String: XauBackupKeychain.tag(owner),
            kSecValueData as String: data
        ]
        let status: OSStatus
        if creating {
            var entry = query.merging(attributes) { _, rhs in rhs }
            entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(entry as CFDictionary, nil)
        } else {
            status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        }
        guard status == errSecSuccess else { throw Failure.unavailable }
    }

    func unlock(_ request: XauInviteGuard, code: String, permit: ProfilePermit) throws -> XauLegacyInvite.Invitation {
        try Task.checkCancellation()
        try permit.check()
        let normalized = try XauInviteGuard.normalize(code)
        let envelope = request.envelope
        let box = try ChaChaPoly.SealedBox(combined: envelope.sealedLink)
        let lookup = query(request)
        let previous = try read(lookup)
        var record = previous ?? Attempts()
        let delay = try record.reserve(at: Date())
        try save(record, lookup, owner: request.owner, creating: previous == nil)
        let secret = try key(normalized, salt: envelope.salt)
        try permit.check()
        try Task.checkCancellation()
        guard var clear = try? ChaChaPoly.open(box, using: secret, authenticating: envelope.header)
        else { throw Failure.later(delay) }
        defer { clear.resetBytes(in: clear.startIndex..<clear.endIndex) }

        let invitation: XauLegacyInvite.Invitation
        do {
            let now = Date()
            let payload = try request.payload(clear, now: now)
            // A group link must not be interpreted as a contact invitation.
            guard payload.link.contains("?xau_invite=") else { throw XauLegacyInvite.Failure.unsupported }
            invitation = try XauLegacyInvite.read(payload.link, now: now)
            guard !invitation.isAddress,
                  envelope.version == 1 || invitation.expiresAt == payload.expiresAt else { throw Failure.malformed }
        } catch Failure.expired, XauLegacyInvite.Failure.expired {
            record.expire()
            try save(record, lookup, owner: request.owner, creating: false)
            throw Failure.expired
        }
        try permit.check()
        try Task.checkCancellation()
        guard SecItemDelete(lookup as CFDictionary) == errSecSuccess else { throw Failure.unavailable }
        return invitation
    }
}
