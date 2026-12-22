// XauXat Next · apresentação independente, baseada nos comportamentos de
// ChatView, ChatItemInfoView e ChatItemForwardingView da build 368 (141caa446).
import SwiftUI

struct MessageSwipe: ViewModifier {
    let outgoing: Bool
    let enabled: Bool
    let reply: () -> Void
    @GestureState private var translation = CGSize.zero

    // A build 368 responde para dentro da conversa, em sentidos opostos.
    private func offset(_ delta: CGSize) -> CGFloat {
        let direction: CGFloat = outgoing ? -1 : 1
        let travel = delta.width * direction
        guard travel > 1.3 * abs(delta.height) else { return 0 }
        return direction * min(56, 0.72 * travel)
    }

    @ViewBuilder func body(content: Content) -> some View {
        if enabled {
            content
                .background(alignment: outgoing ? .trailing : .leading) {
                    Image(systemName: "arrowshape.turn.up.left")
                        .foregroundStyle(.secondary)
                        .opacity(min(1, Double(abs(offset(translation))) / 40))
                        .offset(x: outgoing ? 28 : -28)
                        .accessibilityHidden(true)
                }
                .offset(x: offset(translation))
                .simultaneousGesture(
                    DragGesture(minimumDistance: 12, coordinateSpace: .global)
                        .updating($translation) { drag, value, _ in value = drag.translation }
                        .onEnded { drag in
                            if abs(offset(drag.translation)) >= 42 {
                                reply()
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            }
                        }
                )
                .accessibilityAction(named: Text("Responder"), reply)
        } else {
            content
        }
    }
}

struct ForwardMessagesSheet: View {
    let destinations: [DemoThread]
    let count: Int
    let confirm: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var query = ""
    @State private var target: DemoThread?

    var body: some View {
        NavigationView {
            XauXatSettingsPage(spacing: 0) {
                if destinations.isEmpty {
                    Text("Sem destinos disponíveis.")
                }
                ForEach(destinations.filter { query.isEmpty || $0.name.localizedStandardContains(query) }) { thread in
                    Button { target = thread } label: {
                        XauXatChatRow(thread: thread, palette: XauXatPalette(scheme), contactStyle: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("forward.\(thread.id)")
                }
            }
            .searchable(text: $query, prompt: "Pesquisar")
            .navigationTitle("Reencaminhar para")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
            }
            .alert(item: $target) { chat in
                let prompt = count == 1
                    ? "Reencaminhar a mensagem para \(chat.name)?"
                    : "Reencaminhar \(count) mensagens para \(chat.name)?"
                return Alert(title: Text(prompt), message: Text("Apenas nesta demonstração."),
                             primaryButton: .default(Text("Reencaminhar")) { confirm(chat.id) },
                             secondaryButton: .cancel(Text("Cancelar")))
            }
        }
        .navigationViewStyle(.stack)
    }
}

struct MessageDetailSheet: View {
    let message: DemoMessage
    let name: String
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = XauXatPalette(scheme)
        NavigationView {
            XauXatSettingsPage {
                XauXatSettingsCard(palette: palette) {
                    Group {
                        Label(message.outgoing ? "Tu" : name, systemImage: "person")
                        Label(message.time, systemImage: "clock")
                        if message.forwarded { Label("Reencaminhada", systemImage: "arrowshape.turn.up.right") }
                        if let host = message.previewHost, !message.protectedContent {
                            Label(host, systemImage: "link")
                        }
                        Label("Demonstração local", systemImage: "iphone")
                    }
                    .padding(12)
                }
                if !message.protectedContent {
                    XauXatSectionTitle("MENSAGEM", palette: palette)
                    Text(message.text).textSelection(.enabled)
                    if !message.previousTexts.isEmpty {
                        XauXatSectionTitle("VERSÕES ANTERIORES", palette: palette)
                        ForEach(message.previousTexts.indices.reversed(), id: \.self) { index in
                            Text(message.previousTexts[index]).foregroundStyle(palette.muted)
                        }
                    }
                    if !message.reactions.isEmpty {
                        XauXatSectionTitle("REAÇÕES", palette: palette)
                        ForEach(message.reactions, id: \.self) { reaction in
                            Text("\(reaction)  Tu")
                        }
                    }
                }
            }
            .navigationTitle("Informação da mensagem")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fechar") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
    }
}
