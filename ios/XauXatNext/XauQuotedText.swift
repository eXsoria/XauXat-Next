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
        VStack(alignment: .leading, spacing: 2) {
            if quote.target?.outgoing == true {
                Text("Tu").font(.caption).foregroundColor(.secondary)
            }
            Text(verbatim: MessageFormatting.preview(quote.displayText, truncated: true))
                .font(.subheadline)
                .lineLimit(quote.target?.outgoing == true ? 2 : 3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
        .contentShape(Rectangle())
    }
}

struct XauReplyGesture: ViewModifier {
    let outgoing: Bool
    let reply: (() -> Void)?
    @GestureState(resetTransaction: Transaction(animation: .spring(response: 0.25)))
    private var drag: CGSize = .zero

    @ViewBuilder func body(content: Content) -> some View {
        if let reply {
            let distance = ReplySwipe.offset(drag, outgoing: outgoing)
            content
                .contentShape(Rectangle())
                .background(alignment: outgoing ? .trailing : .leading) {
                    Image(systemName: "arrowshape.turn.up.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundColor(.secondary)
                        .opacity(min(1, Double(abs(distance)) / 40))
                        .offset(x: outgoing ? 28 : -28)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .offset(x: distance)
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12, coordinateSpace: .global)
                        .updating($drag) { value, drag, _ in drag = value.translation }
                        .onEnded { value in
                            guard ReplySwipe.activates(value.translation, outgoing: outgoing) else { return }
                            reply()
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        }
                )
                .accessibilityAction(named: Text("Responder")) { reply() }
        } else {
            content
        }
    }
}
