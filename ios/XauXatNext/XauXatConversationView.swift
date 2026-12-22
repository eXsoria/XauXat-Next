// 2026-12-22 · Conversa real com o histórico e o transporte do Next.
// Referência visual: eXsoria/XauXat 141caa446 (build 368), ChatView,
// ChatInfoToolbar, ComposeMessage e ThemeTypes. Sem código do motor anterior.

import SwiftUI

struct XauXatConversationView: View {
    @ObservedObject var chat: PairedConversation
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @FocusState private var composing: Bool
    @FocusState private var finding: Bool
    @State private var searching = false
    @State private var query = ""

    private var palette: XauXatPalette { XauXatPalette(scheme) }
    private var champagne: Color {
        scheme == .dark ? palette.ivory : Color(red: 146 / 255, green: 113 / 255, blue: 65 / 255)
    }

    // The parent owns the profile, PIN and reactivation after a system prompt.
    // Never keep a copy of the contact or its messages after the engine locks.
    private var live: PairedSnapshot? {
        guard scene == .active, chat.stage == .ready, chat.snapshot?.phase == .active else { return nil }
        return chat.snapshot
    }

    var body: some View {
        Group {
            if let snapshot = live {
                VStack(spacing: 0) {
                    if searching { searchBar }
                    if let notice = chat.notice {
                        Text(verbatim: notice)
                            .font(.footnote).padding(10)
                            .frame(maxWidth: .infinity).background(.regularMaterial)
                    }
                    history(snapshot.rows)
                    composer
                }
                .background(ConversationWallpaper(scheme: scheme))
                .privacySensitive()
                .toolbar {
                    ToolbarItem(placement: .principal) {
                        HStack(spacing: 8) {
                            XauXatAvatar(name: snapshot.name, size: 32)
                            VStack(alignment: .leading, spacing: 0) {
                                Text(verbatim: snapshot.name).font(.headline)
                                Text(verbatim: connectionStatus)
                                    .font(.caption2).foregroundColor(.secondary)
                            }
                            .lineLimit(1)
                        }
                        .accessibilityElement(children: .combine)
                        .privacySensitive()
                    }
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Menu {
                            Button {
                                composing = false
                                searching = true
                            } label: { Label("Pesquisar", systemImage: "magnifyingglass") }
                            Button { chat.startTor() } label: {
                                Label("Voltar a ligar ao Tor", systemImage: "arrow.clockwise")
                            }
                            .disabled(chat.busy || chat.connected)
                            if let access = chat.access {
                                Link(destination: access.source) {
                                    Label("Código desta versão", systemImage: "chevron.left.forwardslash.chevron.right")
                                }
                            }
                        } label: { Image(systemName: "ellipsis").foregroundColor(champagne) }
                        .accessibilityLabel("Mais opções")
                        .accessibilityIdentifier("message.options")
                    }
                }
            } else {
                ZStack {
                    palette.background.ignoresSafeArea()
                    if scene == .active {
                        switch chat.stage {
                        case .opening: ProgressView()
                        case .uncertain, .unavailable:
                            VStack(spacing: 16) {
                                Text("Verifica o histórico antes de repetir a operação.")
                                Button("Reabrir conversa") { Task { await chat.reopen() } }
                            }
                            .multilineTextAlignment(.center).padding()
                        default:
                            Image(systemName: "lock.fill").foregroundColor(palette.muted)
                                .accessibilityLabel("Conversa trancada")
                        }
                    }
                }
            }
        }
        .navigationBarHidden(false)
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: scene) { if $0 != .active { clearSearch() } }
        .onChange(of: chat.stage) { if $0 != .ready { clearSearch() } }
    }

    private var connectionStatus: String {
        if !chat.connected { return "A ligar ao Tor…" }
        if chat.receivingIssue || chat.sendingIssue { return "A recuperar ligação…" }
        return "Tor ligado"
    }

    private func clearSearch() {
        composing = false
        finding = false
        searching = false
        query = ""
    }

    private var searchBar: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundColor(.secondary)
            TextField("Pesquisar mensagens", text: $query)
                .focused($finding)
                .onAppear { finding = true }
                .accessibilityIdentifier("message.search")
            Button("Cancelar") { clearSearch() }
        }
        .padding(12)
        .background(.regularMaterial)
    }

    private func history(_ rows: [XauHistory.Message]) -> some View {
        let visible = searching && !query.isEmpty ? rows.filter { $0.text.localizedStandardContains(query) } : rows
        return GeometryReader { area in
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 8) {
                        if visible.isEmpty {
                            Text(searching ? "Sem resultados" : "Sem mensagens")
                                .font(.callout)
                                .padding(.horizontal, 12).padding(.vertical, 6)
                                .background(.thinMaterial, in: Capsule())
                        }
                        ForEach(visible, id: \.rowID) { message in
                            VStack(alignment: .trailing, spacing: 3) {
                                Text(verbatim: message.text)
                                    .fixedSize(horizontal: false, vertical: true)
                                if message.state != .received {
                                    Text(verbatim: message.status)
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            }
                            .modifier(ChatBubbleStyle(outgoing: message.state != .received))
                            .accessibilityIdentifier("message.bubble")
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .frame(maxWidth: .infinity, minHeight: area.size.height, alignment: .bottom)
                    .contentShape(Rectangle())
                    .onTapGesture { composing = false; finding = false }
                }
                .onAppear { reader.scrollTo("end", anchor: .bottom) }
                .onChange(of: visible.last?.rowID) { _ in
                    if !searching { reader.scrollTo("end", anchor: .bottom) }
                }
                .onChange(of: area.size.height) { _ in
                    if composing { reader.scrollTo("end", anchor: .bottom) }
                }
            }
        }
    }

    private var composer: some View {
        let outline = RoundedRectangle(cornerRadius: 21)
        let draft = Binding<String>(get: { chat.draft }, set: { value in
            guard live != nil, !chat.busy else { return }
            chat.draft = value
        })
        return HStack(alignment: .bottom, spacing: 4) {
            TextField("Mensagem", text: draft)
                .focused($composing)
                .disabled(chat.busy)
                .submitLabel(.send)
                .onSubmit(submit)
                .accessibilityIdentifier("composer")
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(scheme == .dark ? palette.background : Color.white, in: outline)
                .overlay(outline.strokeBorder(Color.secondary.opacity(0.35), lineWidth: 0.5).allowsHitTesting(false))
            Button(action: submit) {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.system(size: 35))
                    .frame(width: 44, height: 44)
            }
            .tint(champagne)
            .disabled(!chat.canSend)
            .accessibilityLabel("Enviar mensagem")
            .accessibilityIdentifier("composer.send")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(.regularMaterial)
    }

    private func submit() {
        guard live != nil, chat.canSend else { return }
        if searching { clearSearch() }
        Task { await chat.enqueue() }
    }
}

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
