import Foundation

/// SimpleX inline formatting is line-based. A marker inside a URL, a
/// filename or a word is not an opening delimiter. No HTML is interpreted.
enum MessageFormatting {
    struct Reveal {
        private var source: String?
        private var indices = Set<Int>()

        func visible(in text: String) -> Set<Int> {
            source?.utf8.elementsEqual(text.utf8) == true ? indices : []
        }

        mutating func toggle(_ index: Int, in text: String) {
            indices = visible(in: text)
            if !indices.insert(index).inserted { indices.remove(index) }
            source = indices.isEmpty ? nil : text
        }
    }

    enum Style: Equatable {
        case plain, bold, italic, strike, snippet, secret, small
        case red, green, blue, yellow, cyan, magenta
    }

    struct Part: Equatable {
        let text: String
        let style: Style
    }

    static let mask = "••••••"

    private static let styles: [Character: Style] = [
        "*": .bold, "_": .italic, "~": .strike, "`": .snippet, "#": .secret
    ]
    private static let colors: [String: Style] = [
        "-": .small, "1": .red, "r": .red, "red": .red, "2": .green, "g": .green, "green": .green,
        "3": .blue, "b": .blue, "blue": .blue, "4": .yellow, "y": .yellow, "yellow": .yellow,
        "5": .cyan, "c": .cyan, "cyan": .cyan, "6": .magenta, "m": .magenta, "magenta": .magenta
    ]

    static func parse(_ text: String, truncated: Bool = false) -> [Part] {
        if XauHistory.Message.protectedContent(text) {
            return [Part(text: "🔒 Conteúdo protegido", style: .plain)]
        }
        guard text.utf8.count <= 16_384, text.contains(where: { $0 == "!" || styles[$0] != nil })
        else { return [Part(text: text, style: .plain)] }
        let chars = Array(text)
        var result: [Part] = []
        var plain = 0
        var i = 0
        func appendPlain(_ end: Int) {
            if plain < end { result.append(Part(text: String(chars[plain..<end]), style: .plain)) }
        }
        while i < chars.count {
            let marker = chars[i]
            guard i == plain || chars[i - 1].isWhitespace,
                  marker == "!" || styles[marker] != nil else { i += 1; continue }
            var start = i + 1
            let style: Style
            if marker == "!" {
                var separator = start
                while separator < chars.count, separator - start <= 7,
                      !chars[separator].isWhitespace { separator += 1 }
                guard separator < chars.count, chars[separator] == " ",
                      let color = colors[String(chars[start..<separator])] else { i += 1; continue }
                style = color
                start = separator + 1
            } else if let value = styles[marker] { style = value }
            else { i += 1; continue }
            var content = start
            if style == .secret {
                while content < chars.count, chars[content] == "#" { content += 1 }
            }
            guard content < chars.count, !chars[content].isWhitespace else { i += 1; continue }
            var end = content
            while end < chars.count, !chars[end].isNewline, chars[end] != marker { end += 1 }
            if end == chars.count, style == .secret, truncated {
                appendPlain(i)
                result.append(Part(text: mask, style: .secret))
                return result
            }
            guard end < chars.count, chars[end] == marker, end > content,
                  !chars[end - 1].isWhitespace else { i += 1; continue }
            if style == .secret {
                while end + 1 < chars.count, chars[end + 1] == "#" { end += 1 }
            }
            appendPlain(i)
            result.append(Part(text: String(chars[start..<end]), style: style))
            i = end + 1
            plain = i
        }
        appendPlain(chars.count)
        return result
    }

    static func preview(_ text: String, truncated: Bool = false) -> String {
        parse(text, truncated: truncated).map { $0.style == .secret ? mask : $0.text }.joined()
    }
}
