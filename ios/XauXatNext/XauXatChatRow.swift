// Adaptado do XauXat 141caa446 (build 368), apps/ios/Shared.
// 2026-12-21 · UI isolada para iOS. Ver ios/README.md e LICENSE.reference.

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

