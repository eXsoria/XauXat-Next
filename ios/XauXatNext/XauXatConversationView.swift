// Implementação SwiftUI própria para a demonstração local do XauXat Next.
// Referência visual: eXsoria/XauXat 141caa446 (build 368), ChatView,
// ChatInfoToolbar, ComposeMessage e ThemeTypes. Sem código do motor anterior.

import SwiftUI

private struct BubbleTip: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: .zero)
        path.addLine(to: CGPoint(x: rect.midX + 2, y: 0))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.maxY),
                          control: CGPoint(x: rect.midX + 2, y: rect.maxY - 2))
        path.addQuadCurve(to: .zero, control: CGPoint(x: 0, y: rect.maxY))
        return path
    }
}

struct ConversationWallpaper: View {
    let scheme: ColorScheme

    var body: some View {
        GeometryReader { area in
            Image("xauxat-chat-wallpaper")
                .resizable()
                .environment(\.colorScheme, scheme)
                .scaledToFill()
                .frame(width: area.size.width, height: area.size.height)
                .clipped()
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

struct ChatBubbleStyle: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    let outgoing: Bool

    func body(content: Content) -> some View {
        let fill = bubbleColor(outgoing: outgoing)
        return content
            .foregroundColor(XauXatPalette(scheme).ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(fill, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .background(alignment: outgoing ? .bottomTrailing : .bottomLeading) {
                BubbleTip()
                    .fill(fill)
                    .frame(width: 16, height: 13)
                    .scaleEffect(x: outgoing ? 1 : -1, y: 1)
                    .offset(x: outgoing ? 5 : -5)
            }
            .padding(outgoing ? .leading : .trailing, 46)
            .frame(maxWidth: .infinity, alignment: outgoing ? .trailing : .leading)
            .accessibilityElement(children: .combine)
    }

    private func bubbleColor(outgoing: Bool) -> Color {
        switch (scheme == .dark, outgoing) {
        case (true, true): return Color(red: 48 / 255, green: 41 / 255, blue: 33 / 255)
        case (true, false): return Color(red: 38 / 255, green: 38 / 255, blue: 39 / 255)
        case (false, true): return Color(red: 241 / 255, green: 233 / 255, blue: 218 / 255)
        case (false, false): return Color(red: 245 / 255, green: 245 / 255, blue: 246 / 255)
        }
    }
}
