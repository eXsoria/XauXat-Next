// XauXat 0.0.1 contact envelope v3, as emitted by KeyChain.swift at 141caa446.
// The embedded public key signs the policy and link, not the person's identity.
import CryptoKit
import Foundation

enum XauLegacyInvite {
    enum Failure: Error, Equatable { case invalid, expired, unsupported }

    struct Invitation: Equatable, Sendable {
        let link: String
        let expiresAt: Int64?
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
        // A caller asking only for the URI cannot preserve the deadline.
        guard invitation.expiresAt == nil else { throw Failure.unsupported }
        return invitation.link
    }

    static func read(_ input: String, now: Date = Date()) throws -> Invitation {
        guard printable(input) else { throw Failure.invalid }
        if !input.contains("?xau_invite="), validLink(input) {
            return Invitation(link: input, expiresAt: nil)
        }
        if input.hasPrefix("simplex:/contact#") { throw Failure.unsupported }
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
        guard envelope.messages, envelope.calls, envelope.links.count == 1 else {
            throw Failure.unsupported
        }
        return Invitation(link: envelope.link, expiresAt: envelope.expiresAt)
    }

    /// The issuer also checks the deadline in the engine, including for a
    /// plain QR when the v3 envelope exceeds the capacity of one symbol.
    static func signedLink(_ link: String, expiresAt: Int64, now: Date = Date()) throws -> String {
        guard now.timeIntervalSince1970 < Double(expiresAt) else { throw Failure.expired }
        guard expiresAt <= 253_402_300_799, validLink(link) else { throw Failure.invalid }
        let key = P256.Signing.PrivateKey()
        let bytes = canonical([link], expiresAt, true, true)
        let signature = try key.signature(for: bytes)
        let envelope = Envelope(version: 3, link: link, links: [link], messages: true, calls: true,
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
