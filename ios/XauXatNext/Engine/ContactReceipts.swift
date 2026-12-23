import Foundation

/// A choice for future delivery confirmations. Opening or reading a row
/// never changes this setting and is never part of the command.
struct ContactReceipts: Decodable, Equatable, Sendable {
    enum Choice: String, CaseIterable, Decodable, Sendable {
        case yes, no, inherited = "default"
    }

    let choice: Choice
    let enabled: Bool

    func title(_ option: Choice) -> String {
        switch option {
        case .yes: return "Sim"
        case .no: return "Não"
        case .inherited: return choice == .inherited && !enabled ? "Predefinição (Não)" : "Predefinição (Sim)"
        }
    }

    func request(_ next: Choice, current: Self?) throws -> [String: String] {
        guard current == self, next != choice else { throw PairedFailure.refused }
        return ["op": "delivery_receipts", "choice": next.rawValue, "expected": choice.rawValue]
    }
}
