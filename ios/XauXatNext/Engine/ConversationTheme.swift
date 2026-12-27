import Foundation

/// Only explicitly selected overrides are saved. Nil colours continue to
/// follow the local app theme, independently in light and dark mode.
struct ConversationTheme: Equatable, Codable, Sendable {
    enum Failure: Error { case invalid, changed }
    enum Mode: String, CaseIterable, Sendable { case both, light, dark }
    enum Layout: String, Codable, CaseIterable, Sendable { case fill, fit, tile }
    enum Wallpaper: Equatable, Codable, Sendable {
        case artwork, solid, photograph(Data)
    }

    struct RGB: Equatable, Codable, Sendable {
        let red: UInt8
        let green: UInt8
        let blue: UInt8

        // Choose the more legible ink for a bubble even when the user
        // selects a very dark colour in light mode, or vice versa.
        var needsLightInk: Bool {
            func linear(_ channel: UInt8) -> Double {
                let x = Double(channel) / 255
                return x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue) < 0.18
        }
    }

    struct Style: Equatable, Codable, Sendable {
        var wallpaper = Wallpaper.artwork
        var layout = Layout.fill
        var scale = 100
        var background: RGB?
        var tint = 0
        var sent: RGB?
        var received: RGB?
        // A contact can deliberately choose the built-in artwork even when
        // a photograph is selected for all other chats. Absent in older files.
        var explicitArtwork: Bool?

        // Values of chatItemFrameColor in the original XauXat. An outgoing
        // bubble keeps the warm tone until a relay accepts the message.
        static func bubble(dark: Bool, outgoing: Bool, sent: Bool = true) -> RGB {
            switch (dark, outgoing, sent) {
            case (true, true, true): return RGB(red: 20, green: 74, blue: 56)
            case (true, true, false): return RGB(red: 64, green: 54, blue: 41)
            case (true, false, _): return RGB(red: 38, green: 38, blue: 38)
            case (false, true, true): return RGB(red: 217, green: 253, blue: 211)
            case (false, true, false): return RGB(red: 225, green: 215, blue: 198)
            case (false, false, _): return RGB(red: 255, green: 255, blue: 255)
            }
        }

        /// Behind the «forwarded» line and a quoted message, at the top of
        /// a bubble (chatItemFrameContextColor of the original). The dark
        /// theme has no colour of its own: it reuses the bubble's at 86%.
        static func context(dark: Bool, outgoing: Bool) -> RGB? {
            if dark { return nil }
            return outgoing ? RGB(red: 214, green: 202, blue: 181) : RGB(red: 246, green: 244, blue: 240)
        }

        func bubble(_ outgoing: Bool) -> RGB? { outgoing ? sent : received }

        // Keep photograph bytes out of descendant views and message actions.
        var bubbleColors: Self { Self(sent: sent, received: received) }

        var valid: Bool {
            guard (50...200).contains(scale), (0...100).contains(tint) else { return false }
            if case let .photograph(data) = wallpaper {
                return (1...ConversationTheme.photoLimit).contains(data.count)
            }
            return true
        }
    }

    static let photoLimit = 1024 * 1024
    static let recordLimit = 2 * photoLimit + 4096
    var light = Style()
    var dark = Style()

    static func context(owner: UUID, history: [UInt8]) -> Data {
        Data("xauxat.next.paired.theme.v1/\(owner.uuidString)/".utf8) + Data(history)
    }

    /// Editing both modes changes only the touched field. A different
    /// photograph or bubble colour in the other mode stays intact.
    mutating func apply(to mode: Mode, _ edit: (inout Style) -> Void) {
        if mode != .dark { edit(&light) }
        if mode != .light { edit(&dark) }
    }

    func style(dark isDark: Bool) -> Style { isDark ? dark : light }

    // Choose a whole mode, never copy a profile photograph into a direct
    // history file. Resetting that mode returns it to live inheritance.
    func style(dark isDark: Bool, inheriting profile: Self?) -> Style {
        let own = style(dark: isDark)
        return own == Style() ? profile?.style(dark: isDark) ?? own : own
    }

    func encoded() throws -> Data {
        guard light.valid, dark.valid else { throw Failure.invalid }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(self)
        guard data.count <= Self.recordLimit else { throw Failure.invalid }
        return data
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= recordLimit else { throw Failure.invalid }
        let theme = try PropertyListDecoder().decode(Self.self, from: data)
        guard theme.light.valid, theme.dark.valid else { throw Failure.invalid }
        return theme
    }
}
