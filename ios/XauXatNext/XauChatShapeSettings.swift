// XauXat 0.0.1 8d263036 · AppearanceSettings.swift and ChatItemClipShape.swift (Levitating Pineapple).
// Copyright © 2022, 2024 SimpleX Chat. See ios/NOTICE.md and LICENSE.reference.
import SwiftUI

private let msgRectMaxRadius: Double = 18
private let msgBubbleMaxRadius: Double = msgRectMaxRadius * 1.2
private let msgTailWidth: Double = 9
private let msgTailMinHeight: Double = msgTailWidth * 1.254 // ~56deg
private let msgTailMaxHeight: Double = msgTailWidth * 1.732 // 60deg

struct XauChatBubbleShape: Shape {
    let outgoing: Bool
    let roundness: Double
    let tail: Bool
    /// Only the last bubble of a group draws its tail.
    var shown = true

    func path(in rect: CGRect) -> Path {
        let roundness = XauChatShape.roundness(self.roundness)
        guard tail else {
            return Path(roundedRect: rect, cornerRadius: msgRectMaxRadius * roundness)
        }
        let w = rect.width
        let h = rect.height
        let rxMax = min(msgBubbleMaxRadius, w / 2)
        let ryMax = min(msgBubbleMaxRadius, h / 2)
        let rx = roundness * rxMax
        let ry = roundness * ryMax
        let tailHeight = min(msgTailMinHeight + roundness * (msgTailMaxHeight - msgTailMinHeight), h / 2)
        var path = Path()
        // top side
        path.move(to: CGPoint(x: rx, y: 0))
        path.addLine(to: CGPoint(x: w - rx, y: 0))
        if roundness > 0 {
            // top-right corner
            path.addQuadCurve(to: CGPoint(x: w, y: ry), control: CGPoint(x: w, y: 0))
        }
        if rect.height > 2 * ry {
            // right side
            path.addLine(to: CGPoint(x: w, y: h - ry))
        }
        if roundness > 0 {
            // bottom-right corner
            path.addQuadCurve(to: CGPoint(x: w - rx, y: h), control: CGPoint(x: w, y: h))
        }
        // bottom side
        if shown {
            path.addLine(to: CGPoint(x: -msgTailWidth, y: h))
            if roundness > 0 && tailHeight > 0 {
                // bottom-left tail
                // distance of control point from touch point, calculated via ratios
                let d = tailHeight - msgTailWidth * msgTailWidth / tailHeight
                // tail control point
                let tc = CGPoint(x: 0, y: h - tailHeight + d * sqrt(roundness))
                // bottom-left tail curve
                path.addQuadCurve(to: CGPoint(x: 0, y: h - tailHeight), control: tc)
            } else {
                path.addLine(to: CGPoint(x: 0, y: h - tailHeight))
            }
            if rect.height > ry + tailHeight {
                // left side
                path.addLine(to: CGPoint(x: 0, y: ry))
            }
        } else {
            path.addLine(to: CGPoint(x: rx, y: h))
            path.addQuadCurve(to: CGPoint(x: 0, y: h - ry), control: CGPoint(x: 0 , y: h))
            if rect.height > 2 * ry {
                // left side
                path.addLine(to: CGPoint(x: 0, y: ry))
            }
        }
        if roundness > 0 {
            // top-left corner
            path.addQuadCurve(to: CGPoint(x: rx, y: 0), control: CGPoint(x: 0, y: 0))
        }
        path.closeSubpath()
        // The Next view receives absolute bounds, including non-zero origins.
        let transform = CGAffineTransform(translationX: outgoing ? rect.maxX : rect.minX, y: rect.minY)
            .scaledBy(x: outgoing ? -1 : 1, y: 1)
        return path.applying(transform)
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
    @EnvironmentObject private var profile: XauProfile
    let palette: XauXatPalette
    @AppStorage(XauChatShape.roundnessKey) private var roundness = XauChatShape.defaultRoundness
    @AppStorage(XauChatShape.tailKey) private var tail = true
    @AppStorage(XauChatShape.photoKey) private var percent: Double?

    var body: some View {
        XauXatSectionTitle("FORMA DAS MENSAGENS", palette: palette).padding(.top, 34)
        XauXatSettingsCard(palette: palette) {
            VStack(alignment: .leading, spacing: 12) {
                VStack {
                    HStack {
                        Text("Boa tarde!").modifier(ChatBubbleFace(outgoing: false))
                        Spacer()
                    }
                    HStack {
                        Spacer()
                        Text("Bom dia!").modifier(ChatBubbleFace(outgoing: true))
                    }
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 16)
                .accessibilityHidden(true)
                HStack {
                    Text("Cantos")
                    Slider(value: Binding(get: { XauChatShape.roundness(roundness) }, set: { roundness = $0 }),
                           in: 0...1, step: 0.05)
                        .accessibilityLabel("Cantos dos balões")
                        .accessibilityIdentifier("appearance.bubbles.corners")
                }
                Toggle("Mostrar cauda", isOn: $tail)
                    .accessibilityIdentifier("appearance.bubbles.tail")
            }
            .padding(16)
        }
        XauXatSectionTitle("FOTOGRAFIAS DE PERFIL", palette: palette).padding(.top, 26)
        XauXatSettingsCard(palette: palette) {
            HStack(spacing: 16) {
                if let photo = profile.publication?.photo {
                    Image(decorative: photo.thumbnail, scale: 1)
                        .renderingMode(.original).resizable().scaledToFill()
                        .modifier(XauProfileImageFrame(size: 60, fallback: XauChatShape.defaultPhoto))
                        .accessibilityHidden(true)
                        .privacySensitive()
                } else {
                    Image("xauxat-mask")
                        .renderingMode(.template).resizable().scaledToFit()
                        .foregroundStyle(palette.ivoryInk).padding(10).background(palette.ivory)
                        .modifier(XauProfileImageFrame(size: 60, fallback: XauChatShape.defaultPhoto))
                        .accessibilityHidden(true)
                }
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
