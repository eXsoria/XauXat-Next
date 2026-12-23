import Foundation
import LZString

struct XauCallSession: Codable, Sendable {
    let rtcSession: String
    let rtcIceCandidates: String
}

/// Interoperates with CustomRTCSessionDescription and RTCIceCandidate in 370.
/// Only compressed JSON crosses the messaging engine. No call-specific key
/// exchange or additional frame encryption is advertised by this audio client.
enum XauCallWire {
    enum Kind: String, Codable { case offer, answer }
    struct Description: Codable {
        let type: Kind
        let sdp: String
    }

    static let sessionLimit = 12_288
    static let extraLimit = 4_096
    static let extraCount = 8
    private static let jsonLimit = 32_768

    static func pack<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let bytes = try encoder.encode(value)
        guard bytes.count <= jsonLimit, bytes.allSatisfy({ $0 < 128 }) else { throw XauCallError.invalidSignal }
        return compressToBase64(input: String(decoding: bytes, as: UTF8.self))
    }

    static func session(_ sdp: String, kind: Kind, candidates: [XauCallCandidate]) throws -> XauCallSession {
        let description = try Description(type: kind, sdp: sanitized(sdp))
        let result = try XauCallSession(rtcSession: pack(description),
                                        rtcIceCandidates: pack(candidates.compactMap(\.relay)))
        guard result.rtcSession.utf8.count + result.rtcIceCandidates.utf8.count <= sessionLimit else {
            throw XauCallError.invalidSignal
        }
        return result
    }

    static func unpack(_ session: XauCallSession, kind: Kind) throws -> (String, [XauCallCandidate]) {
        guard session.rtcSession.utf8.count + session.rtcIceCandidates.utf8.count <= sessionLimit else {
            throw XauCallError.invalidSignal
        }
        let bytes = try expand(session.rtcSession)
        guard let description = try? JSONDecoder().decode(Description.self, from: bytes), description.type == kind
        else { throw XauCallError.invalidSignal }
        return try (sanitized(description.sdp), candidates(session.rtcIceCandidates, limit: sessionLimit))
    }

    static func candidates(_ compressed: String, limit: Int = extraLimit) throws -> [XauCallCandidate] {
        guard compressed.utf8.count <= limit,
              let items = try? JSONDecoder().decode([XauCallCandidate].self, from: expand(compressed)),
              items.count <= 64 else { throw XauCallError.invalidSignal }
        return items.compactMap(\.relay)
    }

    /// Do not pass an address from SDP to WebRTC, including an inline ICE
    /// candidate in an offer. Both peers exchange ICE via the separate array.
    /// Older audio offers include dormant camera and screen transceivers.
    private static func sanitized(_ sdp: String) throws -> String {
        guard sdp.utf8.count <= jsonLimit else { throw XauCallError.invalidSignal }
        let input = sdp.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n")
        var lines = [String]()
        var media = [String]()
        var fingerprint = false
        var origin = false
        var mux = false
        guard input.first == "v=0", input.count < 768 else { throw XauCallError.invalidSignal }
        for line in input {
            guard line.utf8.count <= 2048, line.utf8.allSatisfy({ (32...126).contains($0) }) else {
                throw XauCallError.invalidSignal
            }
            if line.hasPrefix("o=") {
                let fields = line.split(separator: " ")
                guard !origin, fields.count == 6, UInt64(fields[1]) != nil, UInt64(fields[2]) != nil else {
                    throw XauCallError.invalidSignal
                }
                lines.append("o=- \(fields[1]) \(fields[2]) IN IP4 127.0.0.1")
                origin = true
            } else if line.hasPrefix("m=") {
                var fields = line.split(separator: " ")
                guard fields.count >= 4, fields[0] == "m=audio" || fields[0] == "m=video",
                      UInt16(fields[1]) != nil, fields[2] == "UDP/TLS/RTP/SAVPF",
                      !media.isEmpty || fields[1] != "0", media.count < 4 else {
                    throw XauCallError.invalidSignal
                }
                media.append(String(fields[0]))
                if fields[1] != "0" { fields[1] = "9" }
                lines.append(fields.joined(separator: " "))
            } else if line.hasPrefix("c=") {
                lines.append("c=IN IP4 0.0.0.0")
            } else if line.hasPrefix("a=rtcp:") {
                lines.append("a=rtcp:9 IN IP4 0.0.0.0")
            } else if line.hasPrefix("a=") {
                let name = line.prefix { $0 != ":" }.lowercased()
                if ["a=candidate", "a=end-of-candidates", "a=remote-candidates", "a=crypto"].contains(name) {
                    continue
                }
                if line.hasPrefix("a=fingerprint:sha-256 ") { fingerprint = true }
                if media.count == 1 && line == "a=rtcp-mux" { mux = true }
                lines.append(String(line))
            } else if line.hasPrefix("s=") {
                lines.append("s=-")
            } else if line == "v=0" || line.hasPrefix("t=") || line.hasPrefix("b=") {
                lines.append(String(line))
            }
        }
        guard origin, fingerprint, mux, media.first == "m=audio" else { throw XauCallError.invalidSignal }
        return lines.joined(separator: "\r\n") + "\r\n"
    }

    /// Bounded ASCII variant of the LZString decoder (see LZString-LICENSE).
    /// Reject truncated streams, invalid references and expansion beyond the
    /// signaling limit before allocating entries. This isn't RFC 4648 Base64.
    private static func expand(_ value: String) throws -> Data {
        guard value.utf8.count <= sessionLimit, value.utf8.count.isMultiple(of: 4) else {
            throw XauCallError.invalidSignal
        }
        var symbols = [UInt8]()
        var padding = 0
        for byte in value.utf8 {
            if byte == 61 { padding += 1; continue }
            guard padding == 0 else { throw XauCallError.invalidSignal }
            switch byte {
            case 65...90: symbols.append(byte - 65)
            case 97...122: symbols.append(byte - 71)
            case 48...57: symbols.append(byte + 4)
            case 43: symbols.append(62)
            case 47: symbols.append(63)
            default: throw XauCallError.invalidSignal
            }
        }
        guard padding <= 3 else { throw XauCallError.invalidSignal }
        var bit = 0
        func read(_ width: Int) throws -> Int {
            guard bit + width <= symbols.count * 6 else { throw XauCallError.invalidSignal }
            var n = 0
            for step in 0..<width {
                n |= Int((symbols[bit / 6] >> (5 - bit % 6)) & 1) << step
                bit += 1
            }
            return n
        }
        guard try read(2) == 0 else { throw XauCallError.invalidSignal }
        let first = try read(8)
        guard first == 123 || first == 91 else { throw XauCallError.invalidSignal }
        var previous = [UInt8(first)]
        var table: [[UInt8]] = [[], [], [], previous]
        var output = Data(previous)
        var remaining = 4
        var bits = 3
        func advance() {
            remaining -= 1
            if remaining == 0 {
                remaining = 1 << bits
                bits += 1
            }
        }
        while true {
            var code = try read(bits)
            if code == 2 {
                let tail = symbols.count * 6 - bit
                guard tail <= 6, try read(tail) == 0 else { throw XauCallError.invalidSignal }
                return output
            }
            if code < 2 {
                let ascii = try read(code == 0 ? 8 : 16)
                guard ascii < 128 else { throw XauCallError.invalidSignal }
                code = table.count
                table.append([UInt8(ascii)])
                advance()
            }
            guard code <= table.count else { throw XauCallError.invalidSignal }
            let entry = code == table.count ? previous + [previous[0]] : table[code]
            guard output.count + entry.count <= jsonLimit else { throw XauCallError.invalidSignal }
            output.append(contentsOf: entry)
            table.append(previous + [entry[0]])
            advance()
            previous = entry
        }
    }
}
