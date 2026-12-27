// XauXat 370, CIImageView and XauXatExpressionLibrary. See ios/NOTICE.md.
// The inline preview is never the source of the saved sticker.
import SwiftUI
import UIKit

@MainActor
struct XauStickerAccess {
    let scope: XauExpressionScope
    let current: () -> Bool
}

@MainActor
struct XauFavoriteStickerButton: View {
    let data: Data
    let access: XauStickerAccess
    @Environment(\.scenePhase) private var scene
    @State private var saving = false
    @State private var saved = false
    @State private var error: String?

    var body: some View {
        VStack {
            Button { saving = true } label: {
                Label(saved ? "Adicionado aos favoritos" : "Adicionar aos favoritos",
                      systemImage: saved ? "star.fill" : "star")
            }
            .accessibilityIdentifier("attachment.favoriteSticker")
            .buttonStyle(.borderedProminent)
            .disabled(saving || saved || scene != .active)
            if let error { Text(verbatim: error).foregroundStyle(.red).font(.footnote) }
        }
        .task(id: saving) {
            guard saving else { return }
            defer { saving = false }
            guard scene == .active, access.current() else { return }
            error = nil
            do {
                let normalized = try await Task.detached(priority: .userInitiated) { [data] in
                    guard data.count <= XauPickedAttachment.maxBytes,
                          data.starts(with: [0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10])
                    else { throw XauXatExpressionError.invalidFile }
                    return try XauXatExpressionLibrary.normalizeSticker(data)
                }.value
                guard !Task.isCancelled, scene == .active, access.current() else { return }
                try access.scope.open().favoriteSticker(normalized)
                saved = true
                UINotificationFeedbackGenerator().notificationOccurred(.success)
            } catch {
                guard !Task.isCancelled, scene == .active, access.current() else { return }
                self.error = (error as? XauXatExpressionError)?.localizedDescription
                    ?? XauXatExpressionError.unavailable.localizedDescription
            }
        }
        .privacySensitive()
    }
}

/// Keep sender and delivery information legible against a custom wallpaper.
struct XauStickerLabel: ViewModifier {
    let active: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if active {
            content.padding(.horizontal, 7).padding(.vertical, 2).background(.regularMaterial, in: Capsule())
        } else { content }
    }
}

struct XauBubbleFrame: ViewModifier {
    let outgoing: Bool
    let sticker: Bool
    var bottom: CGFloat = 6

    @ViewBuilder func body(content: Content) -> some View {
        if sticker {
            content.padding(.vertical, 4).contentShape(Rectangle())
        } else {
            content.modifier(ChatBubbleFace(outgoing: outgoing, bottom: bottom))
        }
    }
}
