// Adapted from eXsoria/XauXat b69f3e3b6 (370). See ios/NOTICE.md.
import Foundation

enum XauXatExpressionKind: String, Codable, CaseIterable {
    case sticker, sound
}

/// A library can be shared by conversations of the same identity. A pending
/// selection, including a sound that is still in preview, cannot.
struct XauGroupExpressionTarget: Equatable {
    let owner: UUID
    let room: String
    let session: UUID
    let collection: UUID

    func accepts(_ file: String, current: Self?) -> Bool {
        self == current && (file == "image" || file == "voice")
    }
}

struct XauXatExpression: Identifiable, Codable, Equatable {
    let id: UUID
    let kind: XauXatExpressionKind
    let title: String
    let builtin: Bool
    let duration: Int
    var favorite: Bool = false
    var lastUsed: Date? = nil
    // Kept only in the sealed manifest. Older packs have no index.
    var stickerDigest: Data?
}

extension XauXatExpression {
    // Like the 370, reserve only sticker_<UUID>.png with no caption.
    // The Next snapshot uses the filename in place of an empty caption.
    static func sticker(name: String, kind: String, caption: String, available: Bool) -> Bool {
        guard available, kind == "image", name.utf8.count == 48,
              name.hasPrefix("sticker_"), name.hasSuffix(".png"),
              caption.isEmpty || caption.utf8.elementsEqual(name.utf8) else { return false }
        return UUID(uuidString: String(name.dropFirst(8).dropLast(4))) != nil
    }

    static func favorite(_ digest: Data, among items: [Self]) -> [Self]? {
        guard let index = items.firstIndex(where: { $0.kind == .sticker && $0.stickerDigest == digest }) else {
            return nil
        }
        var result = items
        result[index].favorite = true
        return result
    }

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
