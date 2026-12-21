// XauXat 141caa446 (368), XauXatHomeView and NewChat/*.
// Adapted 2026-12-21 for synthetic contacts. See ios/LICENSE.reference and People.md.

import SwiftUI
import CoreImage

struct PeopleNewChat: View {
    @Binding var inbox: DemoInbox
    let startWithQR: Bool
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    private var palette: XauXatPalette { XauXatPalette(scheme) }

    var body: some View {
        NavigationView {
            Group {
                if startWithQR {
                    PeopleScanner(inbox: $inbox)
                } else {
                    XauXatSettingsPage {
                        XauXatSettingsCard(palette: palette) {
                            NavigationLink {
                                PeoplePrivate(inbox: $inbox)
                            } label: {
                                XauXatSettingsRow(palette: palette, symbol: "bubble.left", title: "Nova conversa", value: "Conversa privada")
                            }
                            NavigationLink {
                                PeopleCreateGroup(inbox: $inbox) { dismiss() }
                            } label: {
                                XauXatSettingsRow(palette: palette, symbol: "person.3", title: "Criar grupo", value: "Convidar membros")
                            }
                            .accessibilityIdentifier("xauxat.newGroup")
                            NavigationLink {
                                PeopleAccess(inbox: $inbox, groupID: nil)
                            } label: {
                                XauXatSettingsRow(palette: palette, symbol: "qrcode", title: "Criar código QR privado", value: "Partilhar para ligar")
                            }
                            .accessibilityIdentifier("people.privateQR")
                            NavigationLink {
                                PeopleScanner(inbox: $inbox)
                            } label: {
                                XauXatSettingsRow(palette: palette, symbol: "qrcode.viewfinder", title: "Ler código QR", showSeparator: false)
                            }
                        }
                        .buttonStyle(.plain)
                        .padding(.top, 66)
                    }
                    .navigationTitle("Nova conversa")
                }
            }
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Fechar")
                }
            }
        }
        .navigationViewStyle(.stack)
        .tint(palette.ink)
    }
}

private struct PeoplePrivate: View {
    @Binding var inbox: DemoInbox
    var body: some View {
        XauXatSettingsList {
            Section {
                NavigationLink("Criar código QR privado") { PeopleAccess(inbox: $inbox, groupID: nil) }
                NavigationLink("Ler código QR") { PeopleScanner(inbox: $inbox) }
            }
            Section("Contactos") {
                ForEach(inbox.matching(.direct, search: "").filter { !$0.isLocked && !$0.isBlocked }) { thread in
                    NavigationLink {
                        if let current = inbox.threads.first(where: { $0.id == thread.id && !$0.isLocked && !$0.isArchived }) {
                            XauXatConversationView(initialThread: current, inbox: $inbox)
                                .onAppear { inbox.markRead(thread.id) }
                        }
                    } label: {
                        HStack(spacing: 12) {
                            XauXatAvatar(name: thread.name, size: 36)
                            Text(thread.name)
                        }
                    }
                }
            }
        }
        .navigationTitle("Nova conversa")
    }
}

private struct PeopleCreateGroup: View {
    @Binding var inbox: DemoInbox
    let finish: () -> Void
    @State private var name = ""
    @State private var incognito = false
    @State private var groupID: String?
    private var cleaned: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Group {
            if let groupID {
                PeopleAccess(inbox: $inbox, groupID: groupID)
                    .navigationBarBackButtonHidden(true)
                    .toolbar {
                        ToolbarItem(placement: .navigationBarTrailing) { Button("Concluir", action: finish) }
                    }
            } else {
                XauXatSettingsList {
                    Image(systemName: "person.2.circle.fill")
                        .resizable().scaledToFit().frame(height: 128)
                        .frame(maxWidth: .infinity).foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                    Section {
                        TextField("Nome do grupo", text: $name)
                            .accessibilityIdentifier("people.name")
                        Toggle("Incógnito", isOn: $incognito)
                    } footer: {
                        Text(incognito ? "Será usado um perfil aleatório de exemplo." : "O nome do grupo é visível aos membros.")
                    }
                }
                .navigationTitle("Criar grupo")
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    XauXatPrimaryButton(label: "Criar grupo", enabled: !cleaned.isEmpty && cleaned.count <= 64) {
                        let id = UUID().uuidString
                        var group = DemoThread(id: id, name: cleaned, kind: .group, bio: "", unread: 0, messages: [])
                        if incognito { group.people.incognito = "Sol " + String(id.prefix(4)) }
                        inbox.threads.insert(group, at: 0)
                        groupID = id
                    }
                    .accessibilityIdentifier("people.create")
                    .padding(.horizontal, 22).padding(.vertical, 12).background(.regularMaterial)
                }
            }
        }
    }
}

struct PeopleQR: View {
    let payload: String
    var shareLink: String? = nil
    @State private var sharing = false

    private var image: UIImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(payload.utf8), forKey: "inputMessage")
        guard let output = filter.outputImage,
              let qr = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: qr)
    }

    var body: some View {
        VStack(spacing: 12) {
            if let image {
                Image(uiImage: image).interpolation(.none).resizable().scaledToFit()
                    .frame(maxWidth: 212).padding(24).background(Color.white)
                    .clipShape(RoundedRectangle(cornerRadius: 18))
                    .accessibilityLabel("Código QR de demonstração")
            }
            Button { sharing = true } label: {
                Label("Partilhar exemplo", systemImage: "square.and.arrow.up")
            }
            .buttonStyle(.borderless)
            .sheet(isPresented: $sharing) { PeopleShare(text: shareLink ?? payload) }
            Text("Código de demonstração. Não estabelece uma ligação SimpleX.")
                .font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct PeopleShare: UIViewControllerRepresentable {
    let text: String
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [text], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct PeopleScanner: View {
    @Binding var inbox: DemoInbox
    @State private var denied = false
    @State private var selected: PeopleInvite?
    @State private var payload = ""
    @State private var result: String?
    @State private var decision: String?
    @State private var channel = false

    private var accessible: [PeopleInvite] {
        inbox.peopleInvites.filter { invite in
            guard let group = invite.groupID else { return true }
            return inbox.threads.contains { $0.id == group && !$0.isLocked && !$0.isArchived && $0.people.mayInvite }
        }
    }

    var body: some View {
        XauXatSettingsList {
            Section {
                Image(systemName: "qrcode.viewfinder")
                    .font(.system(size: 90)).frame(maxWidth: .infinity).padding()
                Button("Simular recusa da câmara") { denied = true }
                if denied { Text("Sem acesso à câmara. Usa um convite de exemplo.").font(.footnote) }
                TextField("Código local", text: $payload)
                    .disableAutocorrection(true).textInputAutocapitalization(.never)
                Button("Verificar código") {
                    if let match = accessible.first(where: { $0.payload == payload || $0.demoLink == payload }) {
                        review(match)
                    } else { result = "O código não pertence a esta sessão." }
                }
                .disabled(payload.isEmpty)
            } footer: {
                Text("A demonstração não pede acesso à câmara nem à fototeca.")
            }
            Section("Convites nesta sessão") {
                ForEach(accessible) { invite in
                    Button { review(invite) } label: {
                        VStack(alignment: .leading) {
                            Text(invite.groupID == nil ? "Conversa privada" : "Grupo")
                            Text(String(invite.id.uuidString.prefix(8)) + " · " + (invite.refusal(at: Date()) ?? "Disponível"))
                                .font(.footnote)
                        }
                    }
                }
                Button("Experimentar um convite de canal") { channel = true }
                    .disabled(inbox.threads.contains { $0.id == "demo-channel" })
            }
        }
        .navigationTitle("Ler código QR")
        .alert("Convite de canal", isPresented: $channel) {
            Button("Subscrever") {
                var demo = DemoThread(id: "demo-channel", name: "Novidades", kind: .group, bio: "Canal de exemplo", unread: 0,
                                      messages: [DemoMessage(text: "Bem-vindo ao canal!", outgoing: false, time: "09:00")])
                demo.people.role = .observer
                demo.people.channel = true
                demo.people.members = [PeopleMember(id: "editor", name: "Editor", role: .owner)]
                demo.canSend = false
                inbox.threads.append(demo)
                result = "Canal de exemplo adicionado à lista."
            }
            Button("Recusar", role: .cancel) {}
        } message: { Text("Novidades · Apenas leitura") }
        .sheet(item: $selected, onDismiss: {
            result = decision
            decision = nil
        }) { invite in
            InviteDecision(invite: invite) { value in
                decision = inbox.acceptAccess(invite.id, code: value) ?? "Pedido aceite nesta sessão."
                selected = nil
            } refuse: {
                selected = nil
            }
        }
        .alert("Convite", isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil } })) {
            Button("Fechar") { result = nil }
        } message: { Text(result ?? "") }
    }

    private func review(_ invite: PeopleInvite) {
        if let refusal = invite.refusal(at: Date()) { result = refusal }
        else { selected = invite }
    }
}

private struct InviteDecision: View {
    let invite: PeopleInvite
    let accept: (String) -> Void
    let refuse: () -> Void
    @State private var code = ""
    @State private var decided = false

    var body: some View {
        NavigationView {
            XauXatSettingsPage {
                Text(invite.groupID == nil ? "Aceitar este contacto de exemplo?" : "Simular a entrada de um membro neste grupo?")
                if invite.code != nil {
                    SecureField("Código de acesso", text: $code).keyboardType(.numberPad)
                }
                XauXatPrimaryButton(label: "Aceitar", enabled: !decided) {
                    guard !decided else { return }
                    decided = true
                    accept(code)
                    code = ""
                }
                Button("Recusar", role: .destructive) {
                    guard !decided else { return }
                    decided = true
                    code = ""
                    refuse()
                }
            }
            .navigationTitle("Pedido de ligação")
        }
        .navigationViewStyle(.stack)
    }
}

struct ExternalInviteView: View {
    let link: DemoInviteLink
    @ObservedObject private var account = AccountSession.shared
    @Environment(\.scenePhase) private var phase

    @ViewBuilder var body: some View {
        if phase == .active, account.pendingInvite?.id == link.id,
           link.matches(profile: account.currentID, alternate: account.alternate, locked: account.locked) {
            let result = account.pendingInvite?.result
            let invite = account.invitation(link)
            if let invite, invite.refusal(at: Date()) == nil, result == nil {
                InviteDecision(invite: invite) { code in
                    guard phase == .active else { return }
                    account.acceptInvite(link, code: code)
                } refuse: {
                    account.cancelInvite(link)
                }
            } else {
                NavigationView {
                    XauXatSettingsPage {
                        Text(result ?? invite?.refusal(at: Date()) ?? "Convite indisponível nesta sessão.")
                        Button("Fechar") { account.cancelInvite(link) }
                    }
                    .navigationTitle("Pedido de ligação")
                }
                .navigationViewStyle(.stack)
            }
        }
    }
}
