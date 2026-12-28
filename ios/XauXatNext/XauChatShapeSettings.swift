// XauXat 370 AppearanceSettings.swift and ChatItemClipShape.swift.
// Copyright © 2022, 2024 SimpleX Chat. See ios/NOTICE.md and LICENSE.reference.
import SwiftUI

struct XauChatBubbleShape: Shape {
    let outgoing: Bool
    let roundness: Double
    let tail: Bool
    /// Only the last bubble of a group draws its tail.
    var shown = true

    func path(in rect: CGRect) -> Path {
        let geometry = XauChatShape.Bubble(size: rect.size, roundness: roundness, tail: tail, shown: shown)
        if !tail {
            return Path(roundedRect: rect, cornerRadius: 18 * CGFloat(XauChatShape.roundness(roundness)))
        }
        let x = geometry.radiusX, y = geometry.radiusY
        let w = rect.width, h = rect.height
        func point(_ a: CGFloat, _ b: CGFloat) -> CGPoint {
            CGPoint(x: outgoing ? rect.maxX - a : rect.minX + a, y: rect.minY + b)
        }
        var path = Path()
        path.move(to: point(x, 0))
        path.addLine(to: point(w - x, 0))
        path.addQuadCurve(to: point(w, y), control: point(w, 0))
        path.addLine(to: point(w, h - y))
        path.addQuadCurve(to: point(w - x, h), control: point(w, h))
        if tail && shown {
            let top = h - geometry.tailHeight
            path.addLine(to: point(-geometry.tailWidth, h))
            path.addQuadCurve(to: point(0, top), control: point(0, top + geometry.control))
        } else {
            path.addLine(to: point(x, h))
            path.addQuadCurve(to: point(0, h - y), control: point(0, h))
        }
        path.addLine(to: point(0, y))
        path.addQuadCurve(to: point(x, 0), control: point(0, 0))
        path.closeSubpath()
        return path
    }
}

struct XauProfileImageFrame: ViewModifier {
    let size: CGFloat
    let fallback: Double
    @AppStorage(XauChatShape.photoKey) private var percent: Double?

    func body(content: Content) -> some View {
        let shape = XauChatShape.Portrait(size: size, percent: percent ?? fallback)
        content
            .frame(width: shape.edge, height: shape.edge)
            .clipShape(RoundedRectangle(cornerRadius: shape.radius, style: shape.circular ? .circular : .continuous))
            .frame(width: size, height: size)
    }
}

struct XauChatShapeSettings: View {
    let palette: XauXatPalette
    @AppStorage(XauChatShape.roundnessKey) private var roundness = XauChatShape.defaultRoundness
    @AppStorage(XauChatShape.tailKey) private var tail = true
    @AppStorage(XauChatShape.photoKey) private var percent: Double?

    var body: some View {
        XauXatSectionTitle("FORMA DAS MENSAGENS", palette: palette).padding(.top, 34)
        XauXatSettingsCard(palette: palette) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(spacing: 6) {
                    Text("Recebida").modifier(ChatBubbleFace(outgoing: false))
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text("Enviada").modifier(ChatBubbleFace(outgoing: true))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .padding(.horizontal, 8)
                .accessibilityHidden(true)
                Text("Cantos dos balões").font(.subheadline)
                Slider(value: Binding(get: { XauChatShape.roundness(roundness) }, set: { roundness = $0 }),
                       in: 0...1, step: 0.05)
                    .accessibilityLabel("Cantos dos balões")
                    .accessibilityIdentifier("appearance.bubbles.corners")
                Toggle("Mostrar cauda", isOn: $tail)
                    .accessibilityIdentifier("appearance.bubbles.tail")
            }
            .padding(16)
        }
        XauXatSectionTitle("FOTOGRAFIAS DE PERFIL", palette: palette).padding(.top, 26)
        XauXatSettingsCard(palette: palette) {
            HStack(spacing: 16) {
                Image("xauxat-mask")
                    .renderingMode(.template).resizable().scaledToFit()
                    .foregroundStyle(palette.ivoryInk).padding(10).background(palette.ivory)
                    .modifier(XauProfileImageFrame(size: 60, fallback: XauChatShape.defaultPhoto))
                    .accessibilityHidden(true)
                Slider(value: Binding(
                    get: { XauChatShape.photo(percent ?? XauChatShape.defaultPhoto) },
                    set: { percent = $0 }
                ), in: 0...50, step: 2.5)
                .accessibilityLabel("Cantos das fotografias de perfil")
                .accessibilityIdentifier("appearance.photos.corners")
            }
            .padding(16)
        }
        XauXatSettingsFooter {
            Text("Estas formas aplicam-se a todos os perfis neste dispositivo. A fotografia enviada aos contactos mantém-se igual.")
        }
        Button("Repor formas originais") {
            roundness = XauChatShape.defaultRoundness
            tail = true
            percent = nil
        }
        .frame(minHeight: 44)
        .foregroundStyle(palette.ink)
        .accessibilityIdentifier("appearance.shapes.reset")
    }
}
