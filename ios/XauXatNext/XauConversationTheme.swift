// ChatWallpaper.swift and ThemeModeEditor.swift, XauXat 370.
// Adapted for local direct conversations. See ios/NOTICE.md.
import SwiftUI
import UIKit

private struct XauChatStyleKey: EnvironmentKey {
    static let defaultValue = ConversationTheme.Style()
}

private struct XauBubbleSentKey: EnvironmentKey {
    static let defaultValue = true
}

extension EnvironmentValues {
    var xauChatStyle: ConversationTheme.Style {
        get { self[XauChatStyleKey.self] }
        set { self[XauChatStyleKey.self] = newValue }
    }

    /// False while an outgoing message still waits for a relay. Every view
    /// that knows a delivery state sets it. Only theme previews have none
    /// and show the settled colour.
    var xauBubbleSent: Bool {
        get { self[XauBubbleSentKey.self] }
        set { self[XauBubbleSentKey.self] = newValue }
    }
}

extension ConversationTheme.RGB {
    var color: Color {
        Color(.sRGB, red: Double(red) / 255, green: Double(green) / 255,
              blue: Double(blue) / 255, opacity: 1)
    }

    init?(_ color: Color) {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, alpha: CGFloat = 0
        guard UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else { return nil }
        func byte(_ value: CGFloat) -> UInt8 { UInt8((max(0, min(1, value)) * 255).rounded()) }
        self.init(red: byte(red), green: byte(green), blue: byte(blue))
    }
}

/// Owned by the presented conversation, never by the list of all contacts.
@MainActor
final class XauChatAppearance: ObservableObject {
    @Published private var value: ConversationTheme?
    @Published private(set) var failed = false
    private var access: ConversationThemeStore.Access?
    private var generation = UUID()

    func current(_ chat: PairedConversation, in bookmark: ConversationBookmark) -> ConversationTheme? {
        guard let access, let active = chat.themeAccess(in: bookmark),
              active.permit === access.permit, active.owner == access.owner,
              active.identity == access.identity else { return nil }
        return value
    }

    func clear() {
        generation = UUID()
        access = nil
        value = nil
        failed = false
    }

    func read(_ chat: PairedConversation, in bookmark: ConversationBookmark) async {
        guard !Task.isCancelled, let target = chat.themeAccess(in: bookmark) else { return }
        clear()
        let request = generation
        do {
            let theme = try await ConversationThemeStore.shared.read(target)
            guard !Task.isCancelled, generation == request,
                  chat.themeAccess(in: bookmark)?.permit === target.permit else { return }
            access = target
            value = theme
        } catch {
            if !Task.isCancelled, generation == request,
               chat.themeAccess(in: bookmark)?.permit === target.permit { failed = true }
        }
    }

    func save(_ theme: ConversationTheme, replacing original: ConversationTheme,
              chat: PairedConversation, in bookmark: ConversationBookmark) async throws {
        guard let access, current(chat, in: bookmark) == original else { throw CancellationError() }
        let request = generation
        try await ConversationThemeStore.shared.save(theme, replacing: original, in: access)
        guard generation == request, current(chat, in: bookmark) == original else { throw CancellationError() }
        value = theme
    }
}

struct XauChatWallpaper: View {
    let scheme: ColorScheme
    let style: ConversationTheme.Style

    var body: some View {
        let color = style.background?.color ?? XauXatPalette(scheme).background
        GeometryReader { area in
            ZStack {
                color
                switch style.wallpaper {
                case .artwork:
                    ConversationWallpaper(scheme: scheme)
                        .scaleEffect(CGFloat(style.scale) / 100)
                case .solid: EmptyView()
                case let .photograph(data):
                    XauWallpaperPhoto(data: data, layout: style.layout, scale: CGFloat(style.scale) / 100)
                }
                color.opacity(Double(style.tint) / 100)
            }
            .frame(width: area.size.width, height: area.size.height)
            .clipped()
        }
        // A scaled wallpaper can extend beyond its clipped frame.
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct XauWallpaperPhoto: View {
    let data: Data
    let layout: ConversationTheme.Layout
    let scale: CGFloat
    @State private var loaded: (bytes: Data, image: CGImage)?

    var body: some View {
        ZStack {
            if let loaded, loaded.bytes == data {
                let image = loaded.image
                switch layout {
                case .tile:
                    let density = CGFloat(max(image.width, image.height)) / (150 * scale)
                    Image(uiImage: UIImage(cgImage: image, scale: density, orientation: .up))
                        .resizable(resizingMode: .tile)
                case .fill, .fit:
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: layout == .fill ? .fill : .fit)
                        .scaleEffect(scale)
                }
            }
        }
        .task(id: data) {
            loaded = nil
            let image = await Task.detached(priority: .userInitiated) { [data] in
                XauAvatarPicker.thumbnail(bytes: data)
            }.value
            if !Task.isCancelled, let image { loaded = (data, image) }
        }
    }
}
