// UI adapted 2026-12-21 from XauXat 141caa446 (368), ChatInfoView,
// ContactPreferencesView and GroupChatInfoView. See ios/LICENSE.reference and People.md.

import SwiftUI

struct PeopleDetails: View {
    @Binding var inbox: DemoInbox
    let id: String
    let instance: UUID
    let confirmed: (ContactDeletion) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @State private var pending: ContactDeletion?
    @State private var challenge: ContactDeletion?
    @State private var approved: ContactDeletion?
    @State private var missingPIN = false
    @State private var blocking = false
    @State private var leaving = false

    private var thread: DemoThread? {
        inbox.threads.first { $0.id == id && $0.people.instance == instance && !$0.isArchived && !$0.isLocked }
    }

    private func binding(_ original: DemoThread) -> Binding<DemoThread> {
        Binding(get: { thread ?? original }, set: { update in
            guard let index = inbox.threads.firstIndex(where: {
                $0.id == id && $0.people.instance == instance && !$0.isArchived && !$0.isLocked
            }), update.id == id, update.people.instance == instance else { return }
            inbox.threads[index] = update
        })
    }

    var body: some View {
        NavigationView {
            Group {
                if let thread, !thread.isVault {
                    detail(binding(thread))
                } else {
                    Text("Conversa indisponível")
                }
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Concluir") { dismiss() }
                        .accessibilityIdentifier("people.done")
                }
            }
        }
        .navigationViewStyle(.stack)
        .tint(XauXatPalette(scheme).ink)
        .sheet(item: $challenge, onDismiss: {
            defer { approved = nil }
            if let approved { complete(approved) }
        }) { request in
            if inbox.isCurrent(request) {
                DemoPIN(access: $inbox.access, scope: .app, title: "Confirmar eliminação", approving: request.id) {
                    approved = request
                }
            } else {
                Text("Conversa indisponível")
            }
        }
    }

    private func requestDeletion(_ action: ContactDeletion.Action) {
        guard thread != nil else { return }
        guard inbox.access.has(.app) else {
            missingPIN = true
            return
        }
        pending = inbox.deletion(for: id, action: action)
    }

    private func complete(_ request: ContactDeletion) {
        guard thread != nil, inbox.isCurrent(request) else { return }
        confirmed(request)
        dismiss()
    }

    private func detail(_ item: Binding<DemoThread>) -> some View {
        let chat = item.wrappedValue
        return XauXatSettingsList {
            VStack(spacing: 8) {
                XauXatAvatar(name: chat.name, size: 96)
                Text(chat.name).font(.title2.bold())
                if !chat.bio.isEmpty { Text(chat.bio).foregroundStyle(.secondary) }
                if let alias = chat.people.incognito { Label(alias, systemImage: "theatermasks") }
                Text("Demonstração local").font(.footnote).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .listRowBackground(Color.clear)

            if chat.isGroup && !chat.people.left {
                PeopleGroup(inbox: $inbox, thread: item)
            } else if !chat.isGroup && !chat.isBlocked {
                PeopleConnection(thread: item)
            }
            Section {
                NavigationLink {
                    PeoplePreferences(thread: item)
                } label: {
                    Label("Preferências", systemImage: "switch.2")
                }
                .disabled(chat.isBlocked || chat.people.left)
                if chat.isGroup && chat.people.members.count + 1 > 20 {
                    Text("Os grupos com mais de 20 membros não enviam recibos.")
                } else {
                    Picker("Enviar recibos", selection: item.people.receipts) {
                        ForEach(["Predefinição", "Sim", "Não"], id: \.self) { Text(LocalizedStringKey($0)) }
                    }
                    .disabled(chat.isBlocked || chat.people.left)
                }
                NavigationLink {
                    PeopleAppearance(thread: item)
                } label: {
                    Label("Tema da conversa", systemImage: "photo")
                }
                NavigationLink {
                    XauXatSettingsList {
                        Section {
                            Picker("Apagar mensagens após", selection: item.people.retention) {
                                ForEach(["Nunca", "1 dia", "1 semana", "1 mês", "3 meses", "1 ano"], id: \.self) { Text(LocalizedStringKey($0)) }
                            }
                        } footer: {
                            Text("Opção deste dispositivo. A demonstração não apaga mensagens automaticamente.")
                        }
                    }
                    .navigationTitle("Eliminação automática")
                } label: { Label("Eliminação automática", systemImage: "clock") }
            }
            Section {
                if chat.isGroup {
                    if !chat.people.left {
                        Button("Sair", role: .destructive) { leaving = true }
                    }
                } else {
                    NavigationLink {
                        PeopleReport(thread: item, target: chat.name)
                    } label: {
                        Label("Denunciar contacto", systemImage: "flag")
                    }
                    if !chat.isBlocked {
                        Button("Bloquear contacto", role: .destructive) { blocking = true }
                    } else { Label("Contacto bloqueado", systemImage: "hand.raised") }
                    Button("Limpar conversa", role: .destructive) { requestDeletion(.clear) }
                        .accessibilityIdentifier("people.clear")
                    Button("Eliminar contacto", role: .destructive) { requestDeletion(.remove) }
                        .accessibilityIdentifier("people.remove")
                }
            }
        }
        .navigationTitle(chat.isGroup ? (chat.people.channel ? LocalizedStringKey("Canal") : "Grupo") : "Contacto")
        .alert("Sair?", isPresented: $leaving) {
            Button("Sair", role: .destructive) {
                item.people.left.wrappedValue = true
                item.canSend.wrappedValue = false
                for index in inbox.peopleInvites.indices where inbox.peopleInvites[index].groupID == id {
                    inbox.peopleInvites[index].revoked = true
                    inbox.peopleInvites[index].code = nil
                }
                dismiss()
            }
            Button("Cancelar", role: .cancel) {}
        } message: { Text("O histórico continua disponível nesta sessão.") }
        .alert("Bloquear contacto?", isPresented: $blocking) {
            Button("Bloquear", role: .destructive) {
                item.isBlocked.wrappedValue = true
                item.people.switching.wrappedValue = false
            }
            Button("Cancelar", role: .cancel) {}
        } message: { Text("O histórico mantém-se neste dispositivo. Não será enviada uma denúncia.") }
        .alert("Define um PIN da aplicação", isPresented: $missingPIN) {
            Button("Fechar", role: .cancel) {}
        } message: {
            Text("Antes de limpar uma conversa ou eliminar um contacto, abre Definições → Privacidade e segurança → Bloqueio da aplicação.")
        }
        .alert(pending?.action == .clear ? LocalizedStringKey("Limpar conversa?") : "Eliminar contacto?",
               isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } }),
               presenting: pending) { request in
            Button(request.action == .clear ? LocalizedStringKey("Limpar") : "Eliminar", role: .destructive) {
                guard thread != nil, inbox.isCurrent(request) else { return }
                challenge = request
            }
            Button("Cancelar", role: .cancel) {}
        } message: { request in
            Text(request.action == .clear
                 ? "Apagar o histórico de \(request.name) e manter o contacto nesta sessão."
                 : "Eliminar \(request.name) e o histórico de demonstração.")
        }
    }
}

private struct PeopleAppearance: View {
    @Binding var thread: DemoThread
    @State private var alias = ""
    @State private var wallpaper = "default"
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        XauXatSettingsList {
            if !thread.isGroup {
                Section("Alcunha local") { TextField("Alcunha", text: $alias) }
            }
            Section("Fundo da conversa") {
                Picker("Fundo", selection: $wallpaper) {
                    Text("Predefinição").tag("default")
                    Text("Sem imagem").tag("plain")
                    Text("Claro").tag("light")
                    Text("Escuro").tag("dark")
                }
                .pickerStyle(.inline)
            }
        }
        .navigationTitle("Tema da conversa")
        .onAppear {
            alias = thread.people.alias
            wallpaper = thread.wallpaper
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Guardar") {
                    if !thread.isGroup {
                        let original = thread.people.originalName ?? thread.name
                        thread.people.originalName = original
                        thread.people.alias = alias.trimmingCharacters(in: .whitespacesAndNewlines)
                        thread.name = thread.people.alias.isEmpty ? original : thread.people.alias
                    }
                    thread.wallpaper = wallpaper
                    dismiss()
                }
            }
        }
    }
}

private struct PeopleConnection: View {
    @Binding var thread: DemoThread
    @State private var compare = false
    @State private var repair = false

    var body: some View {
        Section {
            NavigationLink {
                XauXatSettingsPage {
                    Text(thread.name).font(.title3.bold())
                    let sample = "EXEMPLO-" + thread.id
                    PeopleQR(payload: sample)
                    Text(sample).font(.body.monospaced())
                    Toggle("Comparei o exemplo", isOn: $compare)
                    Text("Este código não verifica a identidade de outra pessoa.").font(.footnote)
                }
                .navigationTitle("Código de segurança")
            } label: { Label("Código de segurança", systemImage: "checkmark.shield") }
            NavigationLink {
                XauXatSettingsPage {
                    Text(thread.name).font(.headline)
                    PeopleQR(payload: "CONTACTO-DEMO-" + thread.id)
                }
                .navigationTitle("Endereço")
            } label: { Label("Partilhar endereço", systemImage: "square.and.arrow.up") }
            if thread.people.consumedInvite {
                Label("Convite de utilização única já usado", systemImage: "checkmark")
            }
        }
        Section {
            if thread.people.switching {
                Text("A aguardar o contacto de exemplo")
                Button("Cancelar mudança de endereço", role: .destructive) { thread.people.switching = false }
            } else {
                Button("Mudar endereço de receção") { thread.people.switching = true }
            }
            Button("Reparar ligação") { repair = true }
                .disabled(thread.people.switching)
        } header: { Text("Servidores") } footer: {
            Text("Estas ações só alteram o exemplo local. Não há ligação aos servidores.")
        }
        .alert("Reparar ligação?", isPresented: $repair) {
            Button("Fechar", role: .cancel) {}
        } message: { Text("A renegociação requer uma ligação ativa ao motor.") }
    }
}

private struct PeoplePreferences: View {
    @Binding var thread: DemoThread
    @State private var draft = PeopleOptions()
    @State private var loaded = false
    @Environment(\.dismiss) private var dismiss

    private var editable: Bool { thread.canEditPeopleOptions }

    var body: some View {
        XauXatSettingsList {
            if thread.isGroup {
                Section {
                    Toggle("Enviar mensagens", isOn: $draft.membersCanSend)
                    Toggle("Mensagens privadas", isOn: $draft.directMessages)
                    Toggle("Permitir convites dos membros", isOn: $draft.membersCanInvite)
                } footer: {
                    Text(draft.membersCanSend ? "Os membros podem enviar mensagens." : "Só os administradores e proprietários podem escrever no grupo.")
                }
                .disabled(!editable)
            }
            Section {
                Toggle("Mensagens de voz", isOn: $draft.voice)
                if !thread.isGroup { Toggle("Chamadas", isOn: $draft.calls) }
                Toggle("Reações", isOn: $draft.reactions)
                Toggle("Eliminação completa", isOn: $draft.fullDelete)
                Picker("Validade partilhada", selection: $draft.expiry) {
                    ForEach(["Desativada", "30 segundos", "5 minutos", "1 hora", "1 dia", "1 semana"], id: \.self) { Text(LocalizedStringKey($0)) }
                }
            } footer: {
                Text("Apenas nesta sessão. Não há negociação com outros dispositivos nem eliminação automática.")
            }
            .disabled(!editable)
            if editable {
                Button("Repor alterações") { draft = thread.people.options }
                    .disabled(draft == thread.people.options)
            }
        }
        .navigationTitle("Preferências")
        .onAppear {
            if !loaded {
                draft = thread.people.options
                loaded = true
            }
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Guardar") {
                    if thread.savePeopleOptions(draft) { dismiss() }
                }
                .disabled(!editable || draft == thread.people.options)
            }
        }
    }
}

struct PeopleReport: View {
    @Binding var thread: DemoThread
    let target: String
    @State private var reason = ""
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        XauXatSettingsList {
            Section {
                ForEach(["Spam", "Conteúdo impróprio", "Violação das regras da comunidade", "Perfil impróprio", "Outro motivo"], id: \.self) { choice in
                    Button { reason = choice } label: {
                        HStack {
                            Text(LocalizedStringKey(choice))
                            Spacer()
                            if reason == choice { Image(systemName: "checkmark") }
                        }
                    }
                }
            } footer: {
                Text("A denúncia fica no exemplo local. Não bloqueia o contacto nem é enviada a terceiros.")
            }
            Button("Registar exemplo") {
                thread.people.reports.append(target + " · " + reason)
                dismiss()
            }
            .disabled(reason.isEmpty)
            Button("Cancelar", role: .cancel) { dismiss() }
        }
        .navigationTitle("Denunciar")
    }
}
