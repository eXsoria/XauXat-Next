// An optional, text-only preview. Never resolve a URL while parsing a message.
import Foundation

struct XauWebPreview: Codable, Equatable, Sendable {
    let uri: String
    let title: String
    let description: String

    struct Target: Identifiable, Equatable, Sendable {
        let url: URL
        let host: String
        var id: String { url.absoluteString }

        /// Only a whole, public HTTPS address is eligible. Query strings,
        /// fragments, address literals and invitation routes remain plain text.
        init?(_ raw: String) {
            guard raw.utf8.count <= 2048, raw.hasPrefix("https://"),
                  !raw.contains("%"), !raw.contains("?"), !raw.contains("#"),
                  case let .web(url) = MessageLinks.target(raw), url.absoluteString == raw,
                  let authority = raw.dropFirst(8).split(separator: "/", maxSplits: 1,
                      omittingEmptySubsequences: false).first,
                  !authority.contains(":"), let host = url.host?.lowercased(),
                  host == authority.lowercased(), host.utf8.count <= 253,
                  !url.path.hasPrefix("//") else { return nil }
            let labels = host.split(separator: ".", omittingEmptySubsequences: false)
            let reserved = ["local", "onion", "localhost", "internal", "invalid", "test", "home", "lan", "arpa", "alt"]
            guard labels.count >= 2, let suffix = labels.last, suffix.count > 1,
                  suffix.allSatisfy({ $0.isASCII && $0.isLetter }), !reserved.contains(String(suffix)),
                  labels.allSatisfy({ label in
                      (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
                          !label.hasPrefix("xn--") && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
                  }),
                  !["simplex.chat", "simplex.im", "xauxat.app"].contains(where: {
                      host == $0 || host.hasSuffix("." + $0)
                  }) else { return nil }
            let segment = url.path.lowercased().split(separator: "/").first
            guard !["a", "i", "c", "invitation", "contact", "group-access"].contains(String(segment ?? ""))
            else { return nil }
            self.host = host
            self.url = url
        }

        static func candidate(in text: String) -> Self? {
            guard text.utf8.count <= 16_384, text.contains("https://"),
                  !text.contains("xauxat-code-lock"), !text.contains("simplex:/"),
                  !MessageFormatting.parse(text).contains(where: { $0.style == .secret })
            else { return nil }
            let links = MessageLinks.parse(text).compactMap(\.target)
            guard links.count == 1, case let .web(url) = links[0],
                  text.split(whereSeparator: \.isWhitespace).contains(where: { $0 == url.absoluteString })
            else { return nil }
            return Self(url.absoluteString)
        }
    }

    var safe: Bool {
        guard Target(uri) != nil, !title.isEmpty, title.utf8.count <= 256, description.utf8.count <= 1024 else {
            return false
        }
        for field in [title, description] {
            guard field == Self.clean(field, bytes: 1024), !field.contains("xauxat-code-lock"),
                  !field.contains("://"), !field.contains("simplex:/") else { return false }
        }
        return true
    }

    func matches(_ text: String) -> Bool { safe && Target.candidate(in: text)?.id == uri }

    // Only read a bounded head. Do not instantiate an HTML renderer, run
    // scripts, follow redirects or fetch favicons, images or stylesheets.
    static let maxBytes = 65_536
    static func parse(_ data: Data, from target: Target) -> Self? {
        guard !data.isEmpty, data.count <= maxBytes else { return nil }
        var html = String(decoding: data, as: UTF8.self)
        if let end = html.range(of: "</head", options: .caseInsensitive) {
            html = String(html[..<end.lowerBound])
        }
        guard !html.contains("\u{0000}") else { return nil }
        html = html.replacingOccurrences(of: #"(?is)<!--.*?-->|<(script|style)\b[^>]*>.*?</\1\s*>"#,
                                         with: " ", options: .regularExpression)
        var title = captures(#"(?is)<title\b[^>]*>([^<]{1,4096})</title\s*>"#, html).first
        var top: String?
        var summary: String?
        for tag in captures(#"(?is)<meta\s+([^>]{1,4096})>"#, html).prefix(64) {
            guard let property = captures(#"(?i)(?:^|\s)(?:property|name)\s*=\s*["']([^"']+)["']"#, tag).first,
                  let value = captures(#"(?i)(?:^|\s)content\s*=\s*"([^"]+)""#, tag).first ??
                    captures(#"(?i)(?:^|\s)content\s*=\s*'([^']+)'"#, tag).first else { continue }
            switch property.lowercased() {
            case "og:title": title = value
            case "og:description": top = value
            case "description": summary = value
            default: break
            }
        }
        let card = Self(uri: target.id, title: clean(entities(title ?? ""), bytes: 256),
                        description: clean(entities(top ?? summary ?? ""), bytes: 1024))
        return card.safe ? card : nil
    }

    private static func captures(_ pattern: String, _ text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard match.numberOfRanges > 1, let range = Range(match.range(at: 1), in: text) else { return nil }
            return String(text[range])
        }
    }

    private static func entities(_ text: String) -> String {
        var result = text
        for (escaped, plain) in [("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&nbsp;", " "),
                                 ("&lt;", "<"), ("&gt;", ">"), ("&amp;", "&")] {
            result = result.replacingOccurrences(of: escaped, with: plain)
        }
        return result
    }

    private static func clean(_ input: String, bytes: Int) -> String {
        let words = input.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var result = ""
        for scalar in words.unicodeScalars {
            switch scalar.value {
            case 0...31, 127...159, 0x061C, 0x200B...0x200F, 0x2028...0x202E, 0x2066...0x2069, 0xFFFD: continue
            default: break
            }
            guard result.utf8.count + scalar.utf8.count <= bytes else { break }
            result.unicodeScalars.append(scalar)
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
