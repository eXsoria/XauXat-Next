// Adaptado do XauXat 141caa446 (build 368), apps/ios/Shared.
// 2026-12-21 · UI isolada para iOS. Ver ios/README.md e LICENSE.reference.

import SwiftUI

// XauXatHomeView.swift · o modelo local fornece pré-visualizações e iniciais.
struct XauXatAvatar: View {
    @Environment(\.colorScheme) private var colorScheme
    let name: String
    let size: CGFloat

    var body: some View {
        let palette = XauXatPalette(colorScheme)
        Text(name.split(separator: " ").prefix(2).compactMap { $0.first }.map { String($0) }.joined())
            .font(.system(size: size * 0.36, weight: .semibold))
            .foregroundStyle(palette.ink)
            .frame(width: size, height: size)
            .background(palette.raised, in: Circle())
            .accessibilityHidden(true)
    }
}

struct XauXatChatRow: View {
    let thread: DemoThread
    let palette: XauXatPalette
    let contactStyle: Bool

    private var detail: String {
        if thread.isLocked { return String(localized: "Conversa trancada") }
        return contactStyle ? thread.bio : thread.messages.last?.previewText ?? String(localized: "Ainda sem mensagens")
    }

    var body: some View {
        HStack(spacing: 14) {
            XauXatAvatar(name: thread.name, size: 50)

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(thread.name)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)

                    Spacer(minLength: 10)

                    if !contactStyle {
                        Text(thread.messages.last?.time ?? "")
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(palette.faint)
                    }
                }

                HStack(spacing: 7) {
                    if thread.isLocked || thread.isMuted || thread.isFavorite {
                        Image(systemName: thread.isLocked ? "lock.fill" : thread.isMuted ? "bell.slash.fill" : "star.fill")
                            .font(.system(size: 10, weight: .semibold)).foregroundStyle(palette.faint)
                    }
                    Text(detail)
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(palette.muted)
                        .lineLimit(1)
                        .privacySensitive(!contactStyle)

                    Spacer(minLength: 8)

                    if contactStyle {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(palette.faint)
                    } else if !thread.isLocked && thread.unread > 0 {
                        Text(verbatim: "\(thread.unread)")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(palette.ivoryInk)
                            .frame(minWidth: 21, minHeight: 21)
                            .background(palette.ivory, in: Circle())
                    }
                }
            }
            .offset(y: 1)
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.line.opacity(0.40))
                .frame(height: 0.5)
                .padding(.leading, 64)
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Abre esta conversa")
    }
}
