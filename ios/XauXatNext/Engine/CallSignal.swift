import Foundation

/// Public call metadata contains no description, candidate or relay identity.
struct CallSignal: Decodable, Equatable, Sendable {
    enum Phase: String, Decodable, Sendable {
        case incoming, inviting, offered, answered
        case offerReceived = "offer_received"
    }

    let id: String
    let outgoing: Bool
    let phase: Phase
    let expiresAt: Date
    let extras: Int

    private enum CodingKeys: String, CodingKey {
        case id, phase, outgoing, extras
        case expiresAt = "expires_at"
    }

    init(from decoder: Decoder) throws {
        let value = try decoder.container(keyedBy: CodingKeys.self)
        id = try value.decode(String.self, forKey: .id)
        outgoing = try value.decode(Bool.self, forKey: .outgoing)
        phase = try value.decode(Phase.self, forKey: .phase)
        extras = try value.decode(Int.self, forKey: .extras)
        let seconds = try value.decode(UInt64.self, forKey: .expiresAt)
        guard id.utf8.count == 24, let bytes = Data(base64Encoded: id), bytes.count == 16,
              bytes.base64EncodedString() == id, (1...253_402_300_799).contains(seconds),
              (0...8).contains(extras), phase == .answered || outgoing == (phase == .inviting || phase == .offerReceived)
        else { throw PairedFailure.invalid }
        expiresAt = Date(timeIntervalSince1970: TimeInterval(seconds))
    }

    func valid(at date: Date = Date()) -> Bool { expiresAt > date }

    /// Validate again at the point where a media operation finishes. A
    /// different call to the same contact never inherits previously approved ICE.
    enum Action: Sendable {
        case invite(String)
        case offer(String, String, String?)
        case answer(String, String)
        case extra(String)
        case end

        func command(id: String?, current: CallSignal?, now: Date = Date()) throws -> [String: String] {
            if case .invite(let key) = self {
                guard id == nil, current == nil else { throw PairedFailure.refused }
                return ["op": "call_invite", "call_dh_pub_key": key]
            }
            guard let id, let current, id == current.id, current.valid(at: now) else { throw PairedFailure.refused }
            switch self {
            case .offer(let description, let candidates, _) where current.phase == .incoming,
                 .answer(let description, let candidates) where current.phase == .offerReceived:
                guard !description.isEmpty, !candidates.isEmpty,
                      description.utf8.count + candidates.utf8.count <= 12_288 else { throw PairedFailure.invalid }
                var request = ["op": current.outgoing ? "call_answer" : "call_offer", "id": id,
                        "rtc_session": description, "rtc_ice_candidates": candidates]
                if case .offer(_, _, let key) = self { request["call_dh_pub_key"] = key }
                return request
            case .extra(let candidates) where current.phase == .offered || current.phase == .answered:
                guard (1...4096).contains(candidates.utf8.count) else { throw PairedFailure.invalid }
                return ["op": "call_extra", "id": id, "rtc_ice_candidates": candidates]
            case .end: return ["op": "call_end", "id": id]
            default: throw PairedFailure.refused
            }
        }
    }

    struct Remote: Decodable, Sendable {
        let session: String?
        let candidates: String?
        let extra: [String]
        var publicKey: String? = nil

        private enum CodingKeys: String, CodingKey {
            case publicKey = "call_dh_pub_key"
            case session = "rtc_session", candidates = "rtc_ice_candidates", extra
        }

        func additions(after count: Int) throws -> ArraySlice<String> {
            guard count >= 0, count <= extra.count, extra.count <= 8,
                  extra.allSatisfy({ (1...4096).contains($0.utf8.count) }) else { throw PairedFailure.invalid }
            return extra.dropFirst(count)
        }
    }
}
