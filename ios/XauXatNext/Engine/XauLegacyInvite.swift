// XauXat 0.0.1 contact envelope v3, as emitted by KeyChain.swift at 141caa446.
// The embedded public key signs the policy and link, not the person's identity.
import CryptoKit
import Foundation

enum XauLegacyInvite {
    enum Failure: Error, Equatable { case invalid, expired, unsupported }

    private struct Envelope: Decodable {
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
        guard printable(input) else { throw Failure.invalid }
        if input.hasPrefix("simplex:/invitation#/?") {
            guard validLink(input) else { throw Failure.invalid }
            return input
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

        let expiry = envelope.expiresAt.map { String($0) } ?? "never"
        let fields = ["xauxat-contact-invite-v3", expiry, envelope.messages ? "1" : "0",
                      envelope.calls ? "1" : "0"] + envelope.links
        guard key.isValidSignature(signature, for: Data(fields.joined(separator: "\n").utf8)) else {
            throw Failure.invalid
        }
        // Never discard a deadline or access restriction when handing just a URI to Rust.
        if let deadline = envelope.expiresAt {
            throw now.timeIntervalSince1970 >= Double(deadline) ? Failure.expired : Failure.unsupported
        }
        guard envelope.messages, envelope.calls, envelope.links.count == 1 else {
            throw Failure.unsupported
        }
        return envelope.link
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
              data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "") == value else { return nil }
        return data
    }
}
