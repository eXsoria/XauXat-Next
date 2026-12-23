import Foundation
#if canImport(Darwin)
import Darwin
#endif

enum XauCallError: Error {
    case configuration, permission, unavailable, negotiation, invalidSignal, ended
}

/// Configured by the distributor or supplied in memory for a single call.
/// Credentials are separate from the URL and never enter the signaling codec.
struct XauCallRelay: Codable, Sendable {
    let urls: [String]
    let username: String
    let credential: String

    static var bundled: [Self] {
        guard let value = Bundle.main.object(forInfoDictionaryKey: "XauXatCallRelaysBase64") as? String,
              value.utf8.count <= 16_384, let data = Data(base64Encoded: value),
              let servers = try? JSONDecoder().decode([Self].self, from: data),
              validated(servers) else { return [] }
        return servers
    }

    static func validated(_ servers: [Self]) -> Bool {
        (1...8).contains(servers.count) && servers.allSatisfy { server in
            (1...4).contains(server.urls.count) && server.urls.allSatisfy(validURL)
                && [server.username, server.credential].allSatisfy { field in
                    (1...512).contains(field.utf8.count) && field.utf8.allSatisfy { (33...126).contains($0) }
                }
        }
    }

    /// Strict subset of the TURN URIs used by the 370 client. Never use STUN,
    /// embedded credentials, URL fragments, extra parameters or fallback URLs.
    private static func validURL(_ url: String) -> Bool {
        guard url.utf8.count <= 320, url.utf8.allSatisfy({ (33...126).contains($0) }) else { return false }
        let parts = url.split(separator: "?", omittingEmptySubsequences: false)
        guard parts.count == 1 || (parts.count == 2 && ["transport=udp", "transport=tcp"].contains(parts[1])) else {
            return false
        }
        let address = parts[0].split(separator: ":", omittingEmptySubsequences: false)
        guard address.count == 3, address[0] == "turn" || address[0] == "turns",
              address[2].allSatisfy({ $0.isNumber }), let port = UInt16(address[2]), port > 0 else { return false }
        let host = address[1]
        if host.allSatisfy({ $0.isNumber || $0 == "." }) { return publicAddress(host) }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        return host.utf8.count <= 253 && labels.count > 1 && labels.last?.lowercased() != "local"
            && labels.allSatisfy { label in
                (1...63).contains(label.count) && label.first != "-" && label.last != "-"
                    && label.allSatisfy { $0.isNumber || $0.isLetter || $0 == "-" }
            }
    }

    /// No peer-supplied hostnames, mDNS lookups or local/link-local endpoints.
    static func publicAddress(_ host: Substring) -> Bool {
        if host.contains(":") {
            #if canImport(Darwin)
            var address = in6_addr()
            guard inet_pton(AF_INET6, String(host), &address) == 1 else { return false }
            return withUnsafeBytes(of: address) { $0[0] & 0xE0 == 0x20 }
            #else
            return false
            #endif
        }
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        let octets = parts.compactMap { part -> UInt8? in
            guard let byte = UInt8(part), String(byte) == part else { return nil }
            return byte
        }
        guard octets.count == 4 else { return false }
        switch (octets[0], octets[1]) {
        case (0, _), (10, _), (100, 64...127), (127, _), (169, 254), (172, 16...31),
             (192, 168), (198, 18...19), (224..., _): return false
        default: return true
        }
    }
}

/// The legacy RTCIceCandidate's optional type/protocol fields may be absent.
/// The SDP field determines the route. Rebuild instead of forwarding related
/// addresses, interface identifiers, network cost or untrusted extensions.
struct XauCallCandidate: Codable, Hashable, Sendable {
    let sdpMid: String?
    let sdpMLineIndex: Int?
    let candidate: String

    var relay: Self? {
        guard candidate.utf8.count <= 1024, candidate.utf8.allSatisfy({ (32...126).contains($0) }),
              (0...3).contains(sdpMLineIndex ?? 0), sdpMid.map({ ["0", "1", "2", "3"].contains($0) }) ?? true
        else { return nil }
        let fields = candidate.split(separator: " ")
        guard fields.count >= 8, fields[0].hasPrefix("candidate:"), fields[1] == "1",
              fields[6] == "typ", fields[7] == "relay",
              UInt32(fields[3]) != nil, XauCallRelay.publicAddress(fields[4]),
              let port = UInt16(fields[5]), port > 0 else { return nil }
        let foundation = fields[0].dropFirst(10)
        let transport = fields[2].lowercased()
        guard (1...32).contains(foundation.count),
              foundation.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "+" || $0 == "/" }),
              transport == "udp" || transport == "tcp" else { return nil }
        var value = fields.prefix(8).joined(separator: " ")
        if transport == "tcp" {
            guard let index = fields.firstIndex(of: "tcptype"), fields.indices.contains(index + 1),
                  ["active", "passive", "so"].contains(fields[index + 1]) else { return nil }
            value += " tcptype " + fields[index + 1]
        }
        return Self(sdpMid: sdpMid, sdpMLineIndex: sdpMLineIndex, candidate: value)
    }
}
