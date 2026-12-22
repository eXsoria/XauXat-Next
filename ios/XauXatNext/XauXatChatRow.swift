// Adaptado do XauXat 141caa446 (build 368), apps/ios/Shared.
// 2026-12-22 · Lista ligada ao histórico do contacto. Ver ios/NOTICE.md.

import SwiftUI

// XauXatHomeView.swift · iniciais do contacto.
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
    let snapshot: PairedSnapshot
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase

    var body: some View {
        let palette = XauXatPalette(scheme)
        if phase == .active, snapshot.phase == .active {
            HStack(spacing: 14) {
                XauXatAvatar(name: snapshot.name, size: 50)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: snapshot.name)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(palette.ink)
                            .lineLimit(1)
                        Spacer(minLength: 10)
                        if let last = snapshot.rows.last, last.state != .received {
                            Text(verbatim: last.status)
                                .font(.system(size: 11))
                                .foregroundStyle(palette.muted)
                                .lineLimit(1)
                        }
                    }
                    Text(verbatim: snapshot.rows.last?.text ?? "Ainda sem mensagens")
                        .font(.system(size: 13.5))
                        .foregroundStyle(palette.muted)
                        .lineLimit(1)
                }
                .offset(y: 1)
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
                Rectangle().fill(palette.line.opacity(0.40)).frame(height: 0.5).padding(.leading, 64)
            }
            .accessibilityElement(children: .combine)
            .accessibilityHint("Abre esta conversa")
            .accessibilityIdentifier("chat.row")
            .privacySensitive()
        }
    }
}

