// Adapted from eXsoria/XauXat b69f3e3b6 (370). See ios/NOTICE.md.
import Foundation

enum XauXatExpressionKind: String, Codable, CaseIterable {
    case sticker, sound
}

struct XauXatExpression: Identifiable, Codable, Equatable {
    let id: UUID
    let kind: XauXatExpressionKind
    let title: String
    let builtin: Bool
    let duration: Int
    var favorite: Bool = false
    var lastUsed: Date? = nil
}

extension XauXatExpression {
    static func visible(_ items: [Self], kind: XauXatExpressionKind, pack: String, query: String) -> [Self] {
        let filtered = items.filter {
            $0.kind == kind && (pack == "all" || (pack == "recent" && $0.lastUsed != nil)
                || (pack == "favorites" && $0.favorite) || (pack == "builtin" && $0.builtin)
                || (pack == "mine" && !$0.builtin))
                && (query.isEmpty || $0.title.localizedStandardContains(query))
        }
        return pack == "recent" ? filtered.sorted { ($0.lastUsed ?? .distantPast) > ($1.lastUsed ?? .distantPast) } : filtered
    }
}
