// Implementação SwiftUI própria para a demonstração local do XauXat Next.
// Referência visual: eXsoria/XauXat 141caa446 (build 368), ChatView,
// ChatInfoToolbar, ComposeMessage e ThemeTypes. Sem código do motor anterior.

import SwiftUI

struct XauXatConversationView: View {
    let initialThread: DemoThread
    @Binding var inbox: DemoInbox
    private var id: String { initialThread.id }
    private var thread: DemoThread { inbox.threads.first { $0.id == id } ?? initialThread }
    private var messages: [DemoMessage] { thread.messages }
    private func onSend(_ text: String) { inbox.append(text, to: id) }

    @Environment(\.colorScheme) private var scheme
    @State private var draft = ""
    @State private var searching = false
    @State private var query = ""
    @State private var unavailable = false
    @State private var showingDetails = false
    @State private var contactDeletion: ContactDeletion?
    @Environment(\.dismiss) private var closeConversation
    @FocusState private var composing: Bool

    private var palette: XauXatPalette { XauXatPalette(scheme) }
    private var champagne: Color {
        scheme == .dark ? palette.ivory : Color(red: 146 / 255, green: 113 / 255, blue: 65 / 255)
    }
    private var visibleMessages: [DemoMessage] {
        guard searching, !query.isEmpty else { return messages }
        return messages.filter { $0.text.localizedCaseInsensitiveContains(query) }
    }

    var body: some View {
        VStack(spacing: 0) {
            if searching { searchBar }
            history
            if thread.canSend && !thread.isBlocked {
                composer
            } else {
                Text(thread.isBlocked ? "Contacto bloqueado" : "O envio está desativado nesta conversa.")
                    .font(.footnote).padding().frame(maxWidth: .infinity).background(.regularMaterial)
            }
        }
        .background(backdrop)
        .navigationBarHidden(false)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 10) {
                    XauXatAvatar(name: thread.name, size: 32)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(thread.name).font(.headline)
                        Text("Demonstração local").font(.caption2).foregroundColor(.secondary)
                    }
                    .lineLimit(1)
                }
                .accessibilityElement(children: .combine)
                .contentShape(Rectangle())
                .onTapGesture {
                    if !thread.isVault { showingDetails = true }
                }
                .accessibilityAddTraits(thread.isVault ? [] : .isButton)
                .accessibilityIdentifier("people.details")
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                HStack(spacing: 16) {
                    if !thread.isVault && !thread.isGroup {
                        Button { unavailable = true } label: { Image(systemName: "phone") }
                            .accessibilityLabel("Chamada de áudio")
                    }
                    Menu {
                        Button {
                            composing = false
                            searching = true
                        } label: {
                            Label("Pesquisar", systemImage: "magnifyingglass")
                        }
                        Button { unavailable = true } label: {
                            Label("Ficheiros", systemImage: "doc")
                        }
                    } label: { Image(systemName: "ellipsis") }
                    .accessibilityLabel("Mais opções")
                }
                .foregroundColor(champagne)
            }
        }
        .tint(champagne)
        .sheet(isPresented: $showingDetails, onDismiss: {
            defer { contactDeletion = nil }
            guard let contactDeletion, inbox.isCurrent(contactDeletion) else { return }
            if inbox.confirm(contactDeletion) { closeConversation() }
        }) {
            PeopleDetails(inbox: $inbox, id: id, instance: initialThread.people.instance) {
                contactDeletion = $0
            }
        }
        .alert("Função indisponível", isPresented: $unavailable) {
            Button("Fechar", role: .cancel) {}
        } message: {
            Text("Nesta demonstração só podes escrever e pesquisar texto neste dispositivo.")
        }
    }

    @ViewBuilder private var backdrop: some View {
        if thread.isVault || thread.wallpaper == "plain" {
            palette.background.ignoresSafeArea()
        } else {
            GeometryReader { area in
                Image("xauxat-chat-wallpaper")
                    .resizable()
                    .environment(\.colorScheme, thread.wallpaper == "dark" ? .dark : thread.wallpaper == "light" ? .light : scheme)
                    .scaledToFill()
                    .frame(width: area.size.width, height: area.size.height)
                    .clipped()
            }
            .ignoresSafeArea()
            .accessibilityHidden(true)
        }
    }

    private var searchBar: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundColor(.secondary)
            TextField("Pesquisar mensagens", text: $query)
            Button("Cancelar") { endSearch() }
        }
        .padding(12)
        .background(.regularMaterial)
    }

    private func endSearch() {
        searching = false
        query = ""
    }

    private var history: some View {
        let items = visibleMessages
        return GeometryReader { area in
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 8) {
                        if items.isEmpty {
                            Text(searching ? "Sem resultados" : "Sem mensagens")
                                .font(.callout)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(.thinMaterial, in: Capsule())
                        }
                        ForEach(items) { message in
                            bubble(message)
                        }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .frame(maxWidth: .infinity, minHeight: area.size.height, alignment: .bottom)
                    .contentShape(Rectangle())
                    .onTapGesture { composing = false }
                }
                .onAppear { reader.scrollTo("end", anchor: .bottom) }
                .onChange(of: items.last?.id) { _ in reader.scrollTo("end", anchor: .bottom) }
                .onChange(of: area.size.height) { _ in
                    if composing { reader.scrollTo("end", anchor: .bottom) }
                }
            }
        }
    }

    private func bubble(_ message: DemoMessage) -> some View {
        let fill = bubbleColor(outgoing: message.outgoing)
        return HStack(alignment: .bottom, spacing: 8) {
            Text(message.text)
                .fixedSize(horizontal: false, vertical: true)
            Text(message.time)
                .font(.caption2)
                .foregroundColor(.secondary)
                .fixedSize()
        }
        .foregroundColor(palette.ink)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(fill, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .background(alignment: message.outgoing ? .bottomTrailing : .bottomLeading) {
            BubbleTip()
                .fill(fill)
                .frame(width: 16, height: 13)
                .scaleEffect(x: message.outgoing ? 1 : -1, y: 1)
                .offset(x: message.outgoing ? 5 : -5)
        }
        .padding(message.outgoing ? .leading : .trailing, 46)
        .frame(maxWidth: .infinity, alignment: message.outgoing ? .trailing : .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("message.bubble")
    }

    private func bubbleColor(outgoing: Bool) -> Color {
        switch (scheme == .dark, outgoing) {
        case (true, true): return Color(red: 48 / 255, green: 41 / 255, blue: 33 / 255)
        case (true, false): return Color(red: 38 / 255, green: 38 / 255, blue: 39 / 255)
        case (false, true): return Color(red: 241 / 255, green: 233 / 255, blue: 218 / 255)
        case (false, false): return Color(red: 245 / 255, green: 245 / 255, blue: 246 / 255)
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 4) {
            accessory("plus", "Anexar", size: 22)
            if draft.isEmpty && !thread.isVault {
                Button { unavailable = true } label: {
                    Image("xauxat-mask")
                        .renderingMode(.template)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 24, height: 24)
                        .frame(width: 34, height: 44)
                }
                .foregroundColor(.secondary)
                .accessibilityLabel("Efeitos de voz")
            }
            editor
            if draft.isEmpty {
                accessory("camera", "Câmara", size: 20)
                accessory("mic.fill", "Gravar áudio", size: 21)
            } else {
                Button(action: submit) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 35))
                        .frame(width: 44, height: 44)
                }
                .disabled(draft.allSatisfy { $0.isWhitespace })
                .accessibilityLabel(thread.isVault ? "Guardar nota local" : "Simular envio")
                .accessibilityIdentifier("send")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(.regularMaterial)
    }

    private var editor: some View {
        let outline = RoundedRectangle(cornerRadius: 21)
        return HStack(spacing: 0) {
            TextField(thread.isVault ? "Nota" : "Mensagem", text: $draft)
                .focused($composing)
                .submitLabel(.send)
                .onSubmit(submit)
                .accessibilityIdentifier("composer")
                .padding(.leading, 12)
                .layoutPriority(1)
            if !thread.isVault && draft.isEmpty {
                accessory("waveform", "Sons")
            }
            accessory("face.smiling", "Autocolantes")
        }
        .padding(.trailing, 4)
        .frame(maxWidth: .infinity, minHeight: 44)
        .background(scheme == .dark ? palette.background : Color.white, in: outline)
        .overlay(outline.strokeBorder(Color.secondary.opacity(0.35), lineWidth: 0.5).allowsHitTesting(false))
    }

    private func accessory(_ symbol: String, _ label: String, size: CGFloat = 17) -> some View {
        Button { unavailable = true } label: {
            Image(systemName: symbol)
                .font(.system(size: size))
                .frame(width: 34, height: 44)
        }
        .accessibilityLabel(Text(label))
    }

    private func submit() {
        guard !draft.allSatisfy({ $0.isWhitespace }) else { return }
        endSearch()
        onSend(draft)
        draft = ""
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
