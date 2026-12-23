import Foundation

/// One local history. This timer is never sent as a contact preference.
struct ContactRetention: Equatable, Decodable, Sendable {
    enum Choice: String, CaseIterable, Decodable, Sendable {
        case inherited = "default", never
        case quarter = "900", half = "1800", hour = "3600", fiveHours = "18000"
        case day = "86400", week = "604800", month = "2592000", year = "31536000"

        var deletes: Bool { self != .never && self != .inherited }

        var title: String {
            switch self {
            case .inherited: return "Predefinição (Nunca)"
            case .never: return "Nunca"
            case .quarter: return "15 minutos"
            case .half: return "30 minutos"
            case .hour: return "1 hora"
            case .fiveHours: return "5 horas"
            case .day: return "1 dia"
            case .week: return "1 semana"
            case .month: return "1 mês"
            case .year: return "1 ano"
            }
        }
    }

    let choice: Choice
    let next: Date?
    private let expected: String

    private enum CodingKeys: String, CodingKey { case choice, expected, next = "next_at" }

    init(from decoder: Decoder) throws {
        let value = try decoder.container(keyedBy: CodingKeys.self)
        choice = try value.decode(Choice.self, forKey: .choice)
        expected = try value.decode(String.self, forKey: .expected)
        guard expected.utf8.count == 44, let bytes = Data(base64Encoded: expected),
              bytes.count == 32, bytes.base64EncodedString() == expected else { throw PairedFailure.invalid }
        if let n = try value.decodeIfPresent(UInt64.self, forKey: .next) {
            guard choice.deletes, (1...253_402_300_799).contains(n) else { throw PairedFailure.invalid }
            next = Date(timeIntervalSince1970: TimeInterval(n))
        } else { next = nil }
    }

    func command(_ selected: Choice, current: Self?) throws -> [String: String] {
        guard self == current, selected != choice else { throw PairedFailure.invalid }
        return ["op": "local_retention", "expected": expected, "choice": selected.rawValue]
    }
}
