// XauXat 0.0.1 contact envelope v3, as emitted by KeyChain.swift at 141caa446.
// The embedded public key signs the policy and link, not the person's identity.
import CryptoKit
import Foundation

enum XauLegacyInvite {
    enum Failure: Error, Equatable { case invalid, expired, unsupported }

    struct Invitation: Equatable, Sendable {
        let link: String
        let expiresAt: Int64?
        var access: XauInvitePermissions = .both
        var isAddress: Bool { PersonalAddress.matches(link) }
    }

    private struct Envelope: Codable {
        let version: Int
        let link: String
        let links: [String]
        let messages: Bool
        let calls: Bool
        let expiresAt: Int64?
        let publicKey: String
        let signature: String
    }

    /// Keep the signed bytes intact, including percent-encoded nested query fields.
    /// Rust must still validate the invitation and resolve its server from local pins.
    static func unwrap(_ input: String, now: Date = Date()) throws -> String {
        let invitation = try read(input, now: now)
        // A caller asking only for the URI cannot preserve signed policy.
        guard invitation.expiresAt == nil, invitation.access == .both else { throw Failure.unsupported }
        return invitation.link
    }

    static func read(_ input: String, now: Date = Date()) throws -> Invitation {
        guard printable(input) else { throw Failure.invalid }
        if !input.contains("?xau_invite="), validLink(input) || PersonalAddress.matches(input) {
            return Invitation(link: input, expiresAt: nil)
        }
        if input.hasPrefix("simplex:/contact#") || input.hasPrefix("https://simplex.chat/contact#") {
            throw Failure.unsupported
        }
        if input.hasPrefix("https://xauxat.app/group-access?") { throw Failure.unsupported }

        let parts = input.components(separatedBy: "?xau_invite=")
        guard parts.count == 2, let data = decode(parts[1]),
              let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.version == 3, envelope.links.first == envelope.link,
              envelope.links.allSatisfy(validLink),
              envelope.link.components(separatedBy: "#").first == parts[0],
              let keyData = decode(envelope.publicKey), keyData.count == 65,
              let key = try? P256.Signing.PublicKey(x963Representation: keyData),
              let raw = decode(envelope.signature), raw.count == 64,
              let signature = try? P256.Signing.ECDSASignature(rawRepresentation: raw) else {
            throw Failure.invalid
        }

        let signed = canonical(envelope.links, envelope.expiresAt, envelope.messages, envelope.calls)
        guard key.isValidSignature(signature, for: signed) else {
            throw Failure.invalid
        }
        if let deadline = envelope.expiresAt {
            guard now.timeIntervalSince1970 < Double(deadline) else { throw Failure.expired }
            guard deadline <= 253_402_300_799 else { throw Failure.invalid }
        }
        guard envelope.links.count == 1,
              let access = XauInvitePermissions.checked(messages: envelope.messages, calls: envelope.calls) else {
            throw Failure.unsupported
        }
        return Invitation(link: envelope.link, expiresAt: envelope.expiresAt, access: access)
    }

    /// The issuer also checks the deadline in the engine, including for a
    /// plain QR when the v3 envelope exceeds the capacity of one symbol.
    static func signedLink(_ link: String, expiresAt: Int64?, access: XauInvitePermissions = .both,
                           now: Date = Date()) throws -> String {
        if let expiresAt {
            guard now.timeIntervalSince1970 < Double(expiresAt) else { throw Failure.expired }
            guard expiresAt <= 253_402_300_799 else { throw Failure.invalid }
        }
        guard validLink(link) else { throw Failure.invalid }
        let key = P256.Signing.PrivateKey()
        let bytes = canonical([link], expiresAt, access.canMessage, access.canCall)
        let signature = try key.signature(for: bytes)
        let envelope = Envelope(version: 3, link: link, links: [link], messages: access.canMessage, calls: access.canCall,
                                expiresAt: expiresAt, publicKey: encode(key.publicKey.x963Representation),
                                signature: encode(signature.rawRepresentation))
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let result = String(link.prefix { $0 != "#" }) + "?xau_invite=" + encode(try encoder.encode(envelope))
        guard printable(result) else { throw Failure.invalid }
        return result
    }

    private static func canonical(_ links: [String], _ deadline: Int64?, _ messages: Bool, _ calls: Bool) -> Data {
        let expiry = deadline.map { String($0) } ?? "never"
        let fields = ["xauxat-contact-invite-v3", expiry, messages ? "1" : "0", calls ? "1" : "0"] + links
        return Data(fields.joined(separator: "\n").utf8)
    }

    private static func encode(_ bytes: Data) -> String {
        bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func printable(_ text: String) -> Bool {
        !text.isEmpty && text.utf8.count <= 16_384 && text.utf8.allSatisfy { (33...126).contains($0) }
    }

    private static func validLink(_ text: String) -> Bool {
        guard printable(text) else { return false }
        let parts = text.components(separatedBy: "#")
        guard parts.count == 2 else { return false }
        let base = parts[0], fragment = parts[1]
        if ["simplex:/invitation", "https://simplex.chat/invitation", "https://simplex.chat/invitation/"].contains(base) {
            return fragment.hasPrefix("/?") && fragment.utf8.count > 2
        }
        let target = fragment.prefix { $0 != "?" }.split(separator: "/", omittingEmptySubsequences: false)
        guard target.count == 2, decode(String(target[0]))?.count == 24,
              decode(String(target[1]))?.count == 32 else { return false }
        if base == "simplex:/i" { return fragment.contains("?") }
        guard base.hasPrefix("https://"), base.hasSuffix("/i") else { return false }
        let host = base.dropFirst("https://".count).dropLast(2)
        return !host.isEmpty && host.utf8.count <= 253 && host.allSatisfy {
            $0.isLetter || $0.isNumber || $0 == "-" || $0 == "."
        }
    }

    private static func decode(_ value: String) -> Data? {
        guard !value.isEmpty else { return nil }
        var encoded = value.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        encoded += String(repeating: "=", count: (4 - encoded.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: encoded),
              encode(data) == value else { return nil }
        return data
    }
}

/// Dispatch only. The engine validates the version, queue and operator
/// against the local catalogue. Never decode or rebuild the nested SMP URI.
enum PersonalAddress {
    static func matches(_ text: String) -> Bool {
        guard text.utf8.count <= 16_384, text.utf8.allSatisfy({ (33...126).contains($0) }),
              !text.contains("?xau_invite=") else { return false }
        let pieces = text.components(separatedBy: "#")
        guard pieces.count == 2 else { return false }
        let base = pieces[0], fragment = pieces[1]
        if ["simplex:/contact", "simplex:/contact/", "https://simplex.chat/contact",
            "https://simplex.chat/contact/"].contains(base), fragment.hasPrefix("/?") {
            let query = fragment.dropFirst(2).split(separator: "&", omittingEmptySubsequences: false)
            guard query.count == 2 else { return false }
            return query.contains { $0.hasPrefix("v=") && $0.count > 2 } &&
                query.contains { $0.hasPrefix("smp=") && $0.count > 4 }
        }
        let endpoint = base.hasSuffix("/") ? String(base.dropLast()) : base
        let parts = fragment.components(separatedBy: "?")
        let key = parts[0]
        guard parts.count <= 2, key.utf8.count == 43,
              key.allSatisfy({ $0.isLetter || $0.isNumber || "-_".contains($0) }) else { return false }
        var fields = Set<String>()
        if parts.count == 2 {
            for entry in parts[1].components(separatedBy: "&") {
                let pair = entry.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
                guard pair.count == 2, !pair[1].isEmpty, ["h", "p", "c"].contains(String(pair[0])),
                      fields.insert(String(pair[0])).inserted else { return false }
            }
        }
        if endpoint == "simplex:/a" {
            guard fields.contains("h") else { return false }
        } else {
            guard endpoint.hasPrefix("https://"), endpoint.hasSuffix("/a") else { return false }
            let host = endpoint.dropFirst("https://".count).dropLast(2)
            guard !host.isEmpty, host.utf8.count <= 253,
                  host.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "-" || $0 == "." }) else { return false }
        }
        let value = key.replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/") + "="
        guard let data = Data(base64Encoded: value) else { return false }
        return data.count == 32 && data.base64EncodedString() == value
    }

    static func operation(for link: String) -> String {
        matches(link) ? "request_contact" : "join"
    }
}
