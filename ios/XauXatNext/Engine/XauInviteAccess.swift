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

    // At most one sealed QR per account and contact position, including
    // after reuse. No PIN, short link or signing key in the saved record.
    private struct Issued: Codable {
        let binding: Data
        let qr: String
    }

    private func issuingQuery(_ request: XauInviteGuard.Outbound) -> [String: Any] {
        let slot = "xauxat.next.issued-invite.v1/\(request.owner)/\(request.position)"
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccount as String: Data(SHA256.hash(data: Data(slot.utf8))).base64EncodedString(),
            kSecAttrService as String: "pt.exsoria.xauxat.next.content-attempts.v1",
            kSecAttrSynchronizable as String: false
        ]
    }

    nonisolated static func draft(owner: UUID) throws -> XauInviteGuard.Draft {
        var entropy = [UInt8](repeating: 0, count: 12)
        defer { _ = entropy.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        guard SecRandomCopyBytes(kSecRandomDefault, 12, &entropy) == errSecSuccess else { throw Failure.unavailable }
        return .init(owner: owner, code: try XauInviteGuard.displayCode(entropy))
    }

    func share(_ request: XauInviteGuard.Outbound, code: String?,
               permit: ProfilePermit) throws -> XauInviteGuard.Share {
        try Task.checkCancellation()
        try permit.check()
        try request.check()
        if !request.requiresCode {
            guard code == nil else { throw Failure.malformed }
            let link = try XauLegacyInvite.signedLink(request.material, expiresAt: request.expiresAt,
                                                       access: request.access)
            guard link.utf8.count <= 2953 else { throw Failure.malformed }
            try permit.check()
            return .init(link: link)
        }
        // Preserve the binding for QRs created before restrictions existed.
        let suffix = request.access == .both ? "" : "/\(request.access.rawValue)"
        let binding = Data(SHA256.hash(data: Data("\(request.material)/\(request.expiresAt ?? 0)\(suffix)".utf8)))
        let query = issuingQuery(request)
        var lookup = query
        lookup[kSecReturnData as String] = true
        var item: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &item)
        if status == errSecSuccess {
            guard let data = item as? Data, let previous = try? JSONDecoder().decode(Issued.self, from: data)
            else { throw Failure.unavailable }
            if previous.binding == binding {
                _ = try XauInviteGuard(previous.qr, owner: request.owner)
                try permit.check()
                return .init(link: previous.qr)
            }
        } else if status != errSecItemNotFound {
            throw Failure.unavailable
        }
        guard let code, XauPlusAccess.current.isAuthorized(for: .advancedContactInvites) else {
            throw Failure.unavailable
        }
        let result = try seal(request, code: code, permit: permit)
        try request.check()
        try Task.checkCancellation()
        try permit.check()
        let saved = Issued(binding: binding, qr: result.link)
        let fields: [String: Any] = [
            kSecAttrGeneric as String: XauBackupKeychain.tag(request.owner),
            kSecValueData as String: try JSONEncoder().encode(saved)
        ]
        let written: OSStatus
        if status == errSecItemNotFound {
            var entry = query.merging(fields) { _, rhs in rhs }
            entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            written = SecItemAdd(entry as CFDictionary, nil)
        } else {
            written = SecItemUpdate(query as CFDictionary, fields as CFDictionary)
        }
        guard written == errSecSuccess else { throw Failure.unavailable }
        try permit.check()
        return result
    }

    func seal(_ request: XauInviteGuard.Outbound, code: String, permit: ProfilePermit) throws -> XauInviteGuard.Share {
        try request.check()
        try permit.check()
        var entropy = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, 16, &entropy) == errSecSuccess else { throw Failure.unavailable }
        let salt = Data(entropy)
        let signed = try XauLegacyInvite.signedLink(request.material, expiresAt: request.expiresAt,
                                                    access: request.access)
        let payload = XauInviteGuard.Payload(link: signed, expiresAt: request.expiresAt)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        var plain = try encoder.encode(payload)
        defer { plain.resetBytes(in: plain.startIndex..<plain.endIndex) }
        let secret = try key(XauInviteGuard.normalize(code), salt: salt)
        try permit.check()
        try Task.checkCancellation()
        func envelope(_ data: Data) -> XauInviteGuard.Envelope {
            .init(version: 2, kdf: XauInviteGuard.algorithm, iterations: XauInviteGuard.rounds,
                  salt: salt, sealedLink: data)
        }
        let box = try ChaChaPoly.seal(plain, using: secret, authenticating: envelope(Data()).header)
        let link = try envelope(box.combined).link()
        guard link.utf8.count <= 2953 else { throw Failure.malformed }
        return .init(link: link)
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
