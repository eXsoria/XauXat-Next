import SwiftUI

@MainActor
struct XauShareSettings: View {
    @ObservedObject var shares: XauIncomingShare
    @State private var consent = false

    var body: some View {
        XauXatSettingsPage {
            XauXatSettingsSection {
                Toggle("Receber partilhas", isOn: Binding(
                    get: { shares.enabled },
                    set: { value in
                        if value { consent = true }
                        else { shares.configure(false) }
                    }))
                    .accessibilityIdentifier("incomingShares.enable")
                if shares.enabled {
                    Button("Ver partilhas pendentes") { shares.configure(true) }
                        .buttonStyle(XauXatSettingsActionStyle())
                        .accessibilityIdentifier("incomingShares.check")
                }
            } header: { Text("Neste dispositivo") } footer: {
                Text("Podes partilhar texto, ligações e ficheiros até 8 MB a partir de outras apps. Abre o XauXat e escolhe a conversa para confirmar o envio.")
            }
            .disabled(!shares.available || shares.busy)
            if shares.busy { ProgressView() }
            if let note = shares.note { XauXatSettingsFooter { Text(verbatim: note) } }
        }
        .navigationBarHidden(false)
        .navigationTitle("Partilha de outras apps")
        .alert("Permitir partilhas de outras apps?", isPresented: $consent) {
            Button("Permitir") { shares.configure(true) }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("As partilhas que escolheres ficam cifradas neste dispositivo, mesmo com o XauXat fechado. Para enviar, tens de desbloquear este perfil e confirmar o destino. Desativar a opção preserva as partilhas pendentes.")
        }
    }
}

@MainActor
struct XauReceiveShares: ViewModifier {
    @ObservedObject var shares: XauIncomingShare
    let directory: XauConversations

    func body(content: Content) -> some View {
        content.sheet(item: Binding(get: { shares.sheet }, set: { if $0 == nil { shares.later() } })) { selection in
            XauShareReview(shares: shares, directory: directory, selection: selection)
                .id(selection.id)
        }
    }
}

@MainActor
private struct XauShareReview: View {
    // SimpleX SE/ShareView.swift · 8d263036 · Levitating Pineapple, © 2024 SimpleX Chat (AGPLv3).
    @State private var search = ""
    struct Choice {
        let contact: UUID
        let session: ConversationBookmark
    }

    @ObservedObject var shares: XauIncomingShare
    @ObservedObject var directory: XauConversations
    let selection: XauIncomingShare.Sheet
    @Environment(\.scenePhase) private var scene
    @State private var choice: Choice?
    @State private var deleting = false

    var body: some View {
        NavigationView {
            List {
                if scene == .active, shares.available, selection.id == shares.sheet?.id {
                    if let preview = shares.content(for: selection) {
                        Section("Partilha") {
                            if let file = preview.file {
                                XauSendingFilePreview(file: file)
                                XauMetadataWarning(hasVideo: file.kind == "video", hasDocument: file.kind == "file")
                            }
                            if !preview.item.message.isEmpty {
                                Text(verbatim: preview.item.message).fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        if let choice {
                            confirmation(preview, choice)
                        } else {
                            destinations
                        }
                    } else if shares.busy {
                        ProgressView()
                    }
                    if let note = shares.note {
                        Section { Text(verbatim: note) }
                    }
                    if !shares.busy && shares.pendingID == nil {
                        Button("Ver partilhas pendentes") { shares.configure(true) }
                    }
                }
            }
            .privacySensitive()
            .navigationTitle("Partilhar")
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Pesquisar")
            .disableAutocorrection(true)
            .textInputAutocapitalization(.never)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(shares.pendingID == nil ? "Fechar" : "Mais tarde") { shares.later() }
                        .disabled(shares.busy)
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    if shares.pendingID != nil {
                        Button { deleting = true } label: { Image(systemName: "trash") }
                            .disabled(shares.busy)
                            .accessibilityLabel("Eliminar partilha")
                    }
                }
            }
            .confirmationDialog("Eliminar esta partilha pendente?", isPresented: $deleting, titleVisibility: .visible) {
                Button("Eliminar partilha", role: .destructive) { shares.discard(selection) }
                Button("Cancelar", role: .cancel) {}
            }
        }
        .navigationViewStyle(.stack)
        .interactiveDismissDisabled(shares.busy)
        .onChange(of: shares.pendingID) { _ in choice = nil; deleting = false; search = "" }
        .onChange(of: scene) { if $0 != .active { search = "" } }
    }

    private var destinations: some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let targets = directory.sessions.filter { chat in
            guard let view = chat.shareCandidate(owner: selection.owner) else { return false }
            return query.isEmpty || view.contactName.localizedCaseInsensitiveContains(query)
        }
        return Section("Escolhe uma conversa") {
            if targets.isEmpty { Text(query.isEmpty ? "Não há conversas disponíveis." : "Sem resultados.").foregroundStyle(.secondary) }
            ForEach(targets, id: \.subscriptionID) { chat in
                if let view = chat.shareCandidate(owner: selection.owner) {
                    Button {
                        choice = Choice(contact: chat.subscriptionID, session: chat.bookmark)
                        search = ""
                    } label: {
                        row(chat, view)
                    }
                    .disabled(shares.busy || directory.restoring)
                    .accessibilityIdentifier("incomingShares.destination")
                }
            }
        }
    }

    private func row(_ chat: PairedConversation, _ view: PairedSnapshot) -> some View {
        HStack {
            if let photo = view.photo?.thumbnail {
                Image(decorative: photo, scale: 1)
                    .resizable().scaledToFill()
                    .modifier(XauProfileImageFrame(size: 30, fallback: 50))
            } else {
                Image(systemName: "person.crop.circle.fill")
                    .resizable()
                    .foregroundColor(Color(uiColor: .tertiaryLabel))
                    .frame(width: 30, height: 30)
            }
            XauContactNumber(number: chat.localNumber)
            Text(verbatim: view.contactName).lineLimit(1)
            Spacer()
            radioButton(selected: choice?.contact == chat.subscriptionID)
        }
        .foregroundColor(.primary)
        .contentShape(Rectangle())
    }

    private func confirmation(_ preview: XauSharePreview, _ selected: Choice) -> some View {
        let chat = directory.sessions.first { $0.subscriptionID == selected.contact }
        return Section("Enviar para") {
            if let chat, chat.bookmark === selected.session, let view = chat.shareCandidate(owner: selection.owner) {
                Button { choice = nil } label: { row(chat, view) }
                    .buttonStyle(.plain)
                    .disabled(shares.busy)
                    .accessibilityAddTraits(.isSelected)
                if shares.busy {
                    if preview.file != nil {
                        XauTransferStatus(transfers: chat.transfers, pending: "A preparar…")
                    } else { ProgressView("A guardar…") }
                } else {
                    let ready = chat.canImport(preview, owner: selection.owner, session: selected.session)
                    if !chat.connected {
                        Text("Sem ligação pelo Tor. A partilha fica guardada.")
                        Button("Voltar a ligar") { chat.startTor() }
                    } else if preview.file != nil && chat.access?.fileTransfersEnabled != true {
                        Text("O envio de anexos está indisponível nesta versão.")
                    } else if !ready {
                        Text("A conversa está ocupada. Conclui a operação pendente antes de partilhar.")
                    }
                    Button {
                        shares.send(selection, to: chat, session: selected.session)
                    } label: {
                        Label("Enviar", systemImage: "paperplane.fill")
                    }
                    .disabled(!ready || directory.restoring)
                    .accessibilityIdentifier("incomingShares.send")
                }
            } else {
                Text("A conversa já não está disponível.").foregroundStyle(.secondary)
            }
            Button("Escolher outra conversa") { choice = nil }.disabled(shares.busy)
        }
    }

    private func radioButton(selected: Bool) -> some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .imageScale(.large)
            .foregroundStyle(selected ? Color.accentColor : Color(.tertiaryLabel))
    }
}
