// UI from eXsoria/XauXat 8d263036, Chat/ChatItem/FramedItemView.swift and Chat/ChatView.swift (SimpleX Chat). AGPL-3.0, see ios/NOTICE.md.
// Visual reference: XauXat 0.0.1 ChatView and FramedItemView. See ios/NOTICE.md.
import SwiftUI
import UIKit

struct XauQuotedText: View {
    let quote: ConversationQuote
    var open: ((XauHistory.Message.RowID) -> Void)?

    var body: some View {
        if let target = quote.target, let open {
            Button { open(target) } label: { preview }
                .buttonStyle(.plain)
                .accessibilityHint("Ir para a mensagem citada")
                .accessibilityIdentifier("message.quote")
        } else {
            preview
        }
    }

    private var preview: some View {
        // ciQuotedMsgView of the original. The strip behind it comes from
        // XauBubbleHeader.
        VStack(alignment: .leading, spacing: 2) {
            if quote.target?.outgoing == true {
                Text(verbatim: Self.own).font(.caption).foregroundColor(.secondary).lineLimit(1)
            }
            Text(XauMessageLinks.quotedText(quote.displayText))
                .font(.subheadline)
                .lineLimit(Self.lines(own: quote.target?.outgoing == true))
                .fixedSize(horizontal: false, vertical: true)
        }
        .contentShape(Rectangle())
    }

    /// The original's Portuguese strings say «você»; the Next keeps the
    /// word it uses everywhere else until that is decided.
    static let own = "Tu"
    /// A quote of one's own message gives a line to the name.
    static func lines(own: Bool) -> Int { own ? 2 : 3 }
}

/// The line above a forwarded message: framedItemHeader of the original.
struct XauForwardedLine: View {
    /// The original's Portuguese strings say «encaminhado»; the Next keeps
    /// the word it uses everywhere else until that is decided.
    static let caption = "Reencaminhada"

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "arrowshape.turn.up.forward")
                .resizable().aspectRatio(contentMode: .fit)
                .frame(width: 14, height: 14)
                .accessibilityHidden(true)
            Text(verbatim: Self.caption).font(.caption).italic().lineLimit(1)
        }
        .foregroundColor(.secondary)
        .accessibilityIdentifier("message.forwarded")
    }
}

/// A strip across the top of a bubble, in the context colour, with the
/// rest of the bubble below it. The bubble clips it to its own shape.
struct XauBubbleHeader<Header: View, Content: View>: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.xauChatStyle) private var style
    let outgoing: Bool
    @ViewBuilder let header: () -> Header
    @ViewBuilder let content: () -> Content

    /// The original pads a strip by 12 and the text below it by 14.
    private var line: some View { header().padding(.horizontal, -2).padding(.bottom, 6) }

    private var colour: Color {
        if style.bubble(outgoing) != nil { return Color.secondary.opacity(0.13) }
        if let own = ConversationTheme.Style.context(dark: scheme == .dark, outgoing: outgoing) { return own.color }
        return ConversationTheme.Style.bubble(dark: true, outgoing: outgoing).color.opacity(0.86)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            line
            content().padding(.top, 6)
        }
        // The same line again, only to give the strip the height of the
        // line and the whole width of the bubble, whatever is wider.
        .background(alignment: .topLeading) {
            line.hidden().accessibilityHidden(true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(colour.padding(.horizontal, -XauBubbleHeaderInset.side).padding(.top, -XauBubbleHeaderInset.top))
        }
    }
}

/// The padding ChatBubbleFace puts around the content of a bubble.
enum XauBubbleHeaderInset {
    static let side: CGFloat = 14
    static let top: CGFloat = 6
}

/// The progress slider owns horizontal drags that begin inside it.
struct XauSeekBarBounds: PreferenceKey {
    static var defaultValue: CGRect? { nil }
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        if let frame = nextValue() { value = frame }
    }
}

struct XauReplyGesture<Content: View, Reactions: View>: View {
    let outgoing: Bool
    let reply: (() -> Void)?
    @ViewBuilder let content: () -> Content
    @ViewBuilder let reactions: () -> Reactions
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState(resetTransaction: Transaction(animation: .spring(response: 0.25)))
    private var drag: CGSize = .zero
    @State private var seekBar: CGRect?

    var body: some View {
        let distance = reply == nil ? 0 : ReplySwipe.offset(drag, outgoing: outgoing)
        VStack(alignment: outgoing ? .trailing : .leading, spacing: 3) {
            content()
                .contentShape(Rectangle())
                .background(alignment: outgoing ? .trailing : .leading) {
                    Image(systemName: "arrowshape.turn.up.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .opacity(min(1, Double(abs(distance)) / 40))
                        .offset(x: outgoing ? 28 : -28)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .onPreferenceChange(XauSeekBarBounds.self) { seekBar = $0 }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12, coordinateSpace: .global)
                        .updating($drag) { value, drag, _ in
                            guard reply != nil, seekBar?.contains(value.startLocation) != true else { return }
                            drag = value.translation
                        }
                        .onEnded { value in
                            guard let reply, seekBar?.contains(value.startLocation) != true,
                                  ReplySwipe.activates(value.translation, outgoing: outgoing) else { return }
                            withAnimation(reduceMotion ? nil : .default) { reply() }
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        },
                    including: reply == nil ? .subviews : .all
                )
                .accessibilityActions {
                    if let reply { Button("Responder", action: reply) }
                }
            reactions()
        }
        .offset(x: distance)
    }
}
