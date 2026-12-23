import Foundation
import CryptoKit

/// Safe to retain in the history. Only the visible bubble can hold an Opened value.
struct ConversationTimed: Equatable, Sendable, Decodable {
    typealias Row = XauHistory.Message
    static let placeholder = "Mensagem temporária"
    static let readDelay: UInt64 = 600_000_000
    let ttl: Int
    let expiresAt: Date?

    struct Policy: Sendable, Decodable {
        let allow: String
        let ttl: Int?
        var enabled: Bool { allow == "yes" && (ttl.map(ConversationTimed.valid) ?? true) }
    }

    private enum CodingKeys: String, CodingKey { case ttl, expiresAt = "expires_at" }

    init(from decoder: Decoder) throws {
        let value = try decoder.container(keyedBy: CodingKeys.self)
        ttl = try value.decode(Int.self, forKey: .ttl)
        guard Self.valid(ttl), value.contains(.expiresAt) else { throw PairedFailure.invalid }
        if let seconds = try value.decodeIfPresent(UInt64.self, forKey: .expiresAt) {
            guard let date = Row.creationTime(seconds) else { throw PairedFailure.invalid }
            expiresAt = date
        } else {
            expiresAt = nil
        }
    }

    static func valid(_ seconds: Int) -> Bool { (1...Int(Int32.max)).contains(seconds) }

    func available(at now: Date) -> Bool {
        guard let expiresAt else { return true }
        let remaining = expiresAt.timeIntervalSince(now)
        return remaining > 0 && remaining <= TimeInterval(ttl)
    }

    static func request(_ id: Row.RowID) -> [String: String] {
        ["op": "open_timed", "id": id.bytes.base64EncodedString(),
         "direction": id.outgoing ? "sent" : "received"]
    }

    // The UTF-8 body may expand to six bytes per byte when encoded as JSON.
    static let limit = 6 * 16_384 + 128

    struct Opened: Sendable {
        let text: String
        let expiresAt: Date
    }

    /// State owned by a single on-screen bubble. Protect the current value
    /// from a result that was already in flight when the bubble went away.
    struct Exposure {
        private var permit: ReadPermit?
        private var value: Opened?
        var deadline: Date? { value?.expiresAt }

        mutating func begin() -> ReadPermit {
            hide()
            let request = ReadPermit()
            permit = request
            return request
        }

        mutating func finish(_ request: ReadPermit, _ result: Opened?, at now: Date = Date()) {
            guard request === permit else { return }
            permit = nil
            guard !request.isCancelled, let result, result.expiresAt > now else { return }
            value = result
        }

        mutating func hide() {
            permit?.cancel()
            permit = nil
            value = nil
        }

        func text(for timer: ConversationTimed, at now: Date = Date()) -> String? {
            guard let value, value.expiresAt > now, value.expiresAt.timeIntervalSince(now) <= TimeInterval(timer.ttl),
                  timer.expiresAt == nil || value.expiresAt == timer.expiresAt else { return nil }
            return value.text
        }
    }

    func decode(_ data: Data, size: Int64, now: Date = Date()) throws -> Opened {
        struct Wire: Decodable {
            let text: String
            let expires_at: UInt64
        }
        guard size > 0, size <= Int64(min(Self.limit, data.count)),
              let value = try? JSONDecoder().decode(Wire.self, from: data.prefix(Int(size))),
              !value.text.isEmpty, value.text.utf8.count <= 16_384, !Row.protectedContent(value.text),
              let end = Row.creationTime(value.expires_at),
              expiresAt == nil || expiresAt == end,
              end > now, end.timeIntervalSince(now) <= TimeInterval(ttl) else { throw PairedFailure.refused }
        return Opened(text: value.text, expiresAt: end)
    }

    /// A menu must never send a replacement draft, inherit a reply, or
    /// turn into an ordinary send if the other party changes preferences.
    struct Selection: Identifiable {
        let id = UUID()
        let route: UUID
        let bookmark: ConversationBookmark
        private let fingerprint: Data

        init?(route: UUID, bookmark: ConversationBookmark, text: String) {
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !Row.protectedContent(text) else { return nil }
            self.route = route
            self.bookmark = bookmark
            fingerprint = Data(SHA256.hash(data: Data(text.utf8)))
        }

        func command(seconds: Int, text: String, snapshot: PairedSnapshot?,
                     bookmark: ConversationBookmark) -> [String: String]? {
            guard self.bookmark === bookmark, snapshot?.phase == .active,
                  snapshot?.timedMessages?.enabled == true, ConversationTimed.valid(seconds),
                  Data(SHA256.hash(data: Data(text.utf8))) == fingerprint else { return nil }
            return ["op": "timed", "text": text, "ttl": String(seconds)]
        }
    }

    /// DispatchQueue work is not automatically cancelled when a SwiftUI
    /// task goes away. Recheck on the local lane immediately before the ABI.
    final class ReadPermit: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false

        func cancel() {
            lock.lock()
            defer { lock.unlock() }
            cancelled = true
        }

        func check() throws {
            if isCancelled { throw CancellationError() }
        }

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }
    }

    // A short row must be substantially in view. For long text, measure
    // against the viewport so the message can become readable at any size.
    static func visible(minY: CGFloat, maxY: CGFloat, height: CGFloat) -> Bool {
        guard height > 0, maxY > minY else { return false }
        return min(height, maxY) - max(0, minY) >= min(height, maxY - minY) / 2
    }

    static func wait(until end: Date) async throws {
        while end.timeIntervalSinceNow > 0 {
            let seconds = min(86_400, max(0.01, end.timeIntervalSinceNow))
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
        }
        try Task.checkCancellation()
    }
}

extension PairedSnapshot {
    var nextExpiry: Date? {
        let shared = rows.compactMap { $0.timed?.expiresAt }.min()
        return [shared, localRetention?.next, call?.expiresAt].compactMap { $0 }.min()
    }
}

extension XauHistory.Message {
    var unopenedTimer: Bool {
        state == .received && timed != nil && timed?.expiresAt == nil && !markedDeleted
    }
}

/// Same duration units and ranges as the 370 custom time picker.
enum TimedUnit: Int, CaseIterable {
    case second = 1, minute = 60, hour = 3600, day = 86400, week = 604800, month = 2592000

    var maximum: Int {
        switch self {
        case .second, .minute: return 120
        case .hour: return 72
        case .day: return 60
        case .week: return 52
        case .month: return 12
        }
    }

    static func components(_ seconds: Int) -> (unit: TimedUnit, count: Int) {
        // The peer can suggest exact values outside the normal wheels
        // (e.g. 121 seconds). Never silently round them to another TTL.
        guard ConversationTimed.valid(seconds) else { return (.minute, 5) }
        let unit = allCases.reversed().first { seconds.isMultiple(of: $0.rawValue) } ?? .second
        return (unit, seconds / unit.rawValue)
    }

    func choices(suggestion: Int) -> [Int] {
        let selected = Self.components(suggestion)
        var choices = Array(1...maximum)
        if self == selected.unit, selected.count > maximum { choices.append(selected.count) }
        return choices
    }

    func label(_ count: Int) -> String {
        switch self {
        case .second: return count == 1 ? "segundo" : "segundos"
        case .minute: return count == 1 ? "minuto" : "minutos"
        case .hour: return count == 1 ? "hora" : "horas"
        case .day: return count == 1 ? "dia" : "dias"
        case .week: return count == 1 ? "semana" : "semanas"
        case .month: return count == 1 ? "mês" : "meses"
        }
    }

    private var abbreviation: String {
        switch self {
        case .second: return "s"
        case .minute: return "min"
        case .hour: return "h"
        case .day: return "d"
        case .week: return "sem"
        case .month: return "mês"
        }
    }

    static func duration(_ seconds: Int, compact: Bool = false) -> String {
        let (unit, count) = components(seconds)
        if compact && unit != .month { return String(count) + unit.abbreviation }
        return "\(count) \(unit.label(count))"
    }
}
