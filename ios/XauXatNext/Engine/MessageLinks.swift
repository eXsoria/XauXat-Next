import Foundation

/// Pure text parsing. No URL lookup, no remote detector and no preview request.
/// An invitation, even one the engine cannot read yet, is never a browser link.
enum MessageLinks {
    enum Target: Equatable {
        case invitation(String)
        case web(URL)
    }

    struct Part: Equatable {
        let text: String
        let target: Target?
        init(_ text: String, _ target: Target? = nil) {
            self.text = text
            self.target = target
        }
    }

    private static let expression = try? NSRegularExpression(
        pattern: #"(?i)(?<![\p{L}\p{N}_:/])(?:simplex:/|https?://)[^\s<>"“”]+"#)

    static func parse(_ text: String) -> [Part] {
        guard text.utf8.count <= 16_384, text.contains(":/"), let expression,
              !XauHistory.Message.protectedContent(text) else { return [Part(text)] }
        let matches = expression.matches(in: text, range: NSRange(text.startIndex..., in: text))
        var index = text.startIndex
        var parts = [Part]()
        for match in matches.prefix(24) {
            guard let range = Range(match.range, in: text) else { continue }
            var raw = text[range]
            while let last = raw.last, ".,;!)]}»".contains(last) { raw = raw.dropLast() }
            guard let action = target(String(raw)) else { continue }
            if index < range.lowerBound { parts.append(Part(String(text[index..<range.lowerBound]))) }
            parts.append(Part(String(raw), action))
            index = raw.endIndex
        }
        if index < text.endIndex { parts.append(Part(String(text[index...]))) }
        return parts
    }

    static func target(_ raw: String) -> Target? {
        guard !raw.isEmpty, raw.utf8.count <= 16_384, !raw.contains("\\"),
              raw.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
        if raw.hasPrefix("simplex:/") && !raw.hasPrefix("simplex://") { return .invitation(raw) }
        guard let address = URLComponents(string: raw), let scheme = address.scheme?.lowercased(),
              scheme == "https" || scheme == "http", address.user == nil, address.password == nil,
              let host = address.host?.lowercased(), !host.isEmpty,
              host.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "-.".contains($0)) }),
              let url = address.url else { return nil }
        let path = address.path.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        let hasPolicy = raw.contains("?xau_invite=")
        if (host == "simplex.chat" && ["invitation", "contact"].contains(path)) ||
            (host == "xauxat.app" && path == "group-access") ||
            (path == "a" && address.fragment != nil) ||
            (["i", "c"].contains(path) && (address.fragment != nil || hasPolicy)) {
            guard scheme == "https" else { return nil }
            return .invitation(raw)
        }
        var check = raw.lowercased()
        for depth in 0...3 {
            if ["xau_invite", "xau_group", "simplex:/", "smp://", "simplex.chat/invitation",
                "simplex.chat/contact", "/i#", "/c#", "/a#", "xauxat.app/group-access"].contains(where: { check.contains($0) }) {
                return nil
            }
            guard let decoded = check.removingPercentEncoding else { return nil }
            if decoded == check { return .web(url) }
            guard depth < 3 else { return nil }
            check = decoded.lowercased()
        }
        return nil
    }
}
