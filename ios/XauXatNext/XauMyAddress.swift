// Personal address and request controls from UserAddressView in XauXat 370.
// The inbox belongs to the currently unlocked identity. See ios/NOTICE.md.
import SwiftUI
import UIKit

struct XauAddressShortcut: View {
    @ObservedObject var inbox: XauAddressInbox
    let onlyRequests: Bool
    @EnvironmentObject private var profile: XauProfile
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let count = inbox.owner == profile.slotID ? (inbox.status?.requests.count ?? 0) : 0
        if !onlyRequests || count > 0 {
            NavigationLink { XauMyAddress(inbox: inbox) } label: {
                XauXatSettingsRow(palette: XauXatPalette(scheme), symbol: count == 0 ? "at" : "person.badge.plus",
                                  title: count == 0 ? "O meu endereço" : "Pedidos de contacto",
                                  value: count == 0 ? nil : String(count), showSeparator: false)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("address.open")
        }
    }
}

private struct XauAddressConsent: View {
    @ObservedObject var inbox: XauAddressInbox
    @ObservedObject var chat: PairedConversation
    let request: String
    let owner: UUID
    @EnvironmentObject private var directory: XauConversations
    @EnvironmentObject private var profile: XauProfile
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss
    @State private var avatar: CGImage?
    @State private var approving = false
    private var palette: XauXatPalette { XauXatPalette(scheme) }

    var body: some View {
        NavigationView {
            XauXatSettingsPage(spacing: 24) {
                if scene == .active, inbox.owner == owner, owner == profile.slotID {
                    if let entry = inbox.status?.request(request), let name = profile.name, chat.snapshot == nil {
                        XauXatAvatar(placement: .details, image: avatar)
                            .frame(maxWidth: .infinity)
                        Text(verbatim: ProfileName.singleLine(entry.name))
                            .font(.title2.bold()).frame(maxWidth: .infinity)
                        XauProfileText(details: entry.details)
                        XauContactPrivacy(chat: chat, palette: palette)
                        let pairing = chat.pairingProfile(named: name)
                        if chat.incognito == nil {
                            XauProfileSharing(approved: pairing, accepting: true)
                        }
                        XauConnectionStatus(chat: chat)
                        let session = chat.bookmark
                        let ready = !approving && !chat.busy && !inbox.busy && chat.stage == .ready &&
                            chat.connected && inbox.connected && !chat.incognitoIssue && ProfileName.valid(name)
                        XauXatPrimaryButton(label: "Aceitar contacto", enabled: ready) {
                            guard ready else { return }
                            approving = true
                            Task { @MainActor in
                                defer { approving = false }
                                guard owner == profile.slotID, scene == .active,
                                      let current = profile.name, ProfileName.same(name, current) else { return }
                                if await inbox.accept(request, as: owner, using: chat, session: session,
                                                      name: current, approved: pairing) { dismiss() }
                            }
                        }
                        .accessibilityIdentifier("address.accept")
                    } else if approving {
                        ProgressView()
                    } else {
                        Text("O pedido já não está pendente. Confirma o estado da ligação em Conversas.")
                    }
                }
            }
            .privacySensitive()
            .navigationTitle("Pedido de contacto")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fechar") { dismiss() }.disabled(approving)
                }
            }
        }
        .navigationViewStyle(.stack)
        .interactiveDismissDisabled(approving)
        .onChange(of: profile.slotID) { _ in avatar = nil; dismiss() }
        .task(id: scene) {
            avatar = nil
            guard scene == .active, profile.slotID == owner, inbox.owner == owner else { return }
            await directory.prepare(chat, profile: profile)
            guard !Task.isCancelled, profile.slotID == owner, inbox.owner == owner,
                  let data = inbox.status?.request(request)?.image else { return }
            let image = await Task.detached(priority: .userInitiated) { ContactPhoto.decode(data) }.value
            guard !Task.isCancelled, scene == .active, profile.slotID == owner, inbox.owner == owner,
                  inbox.status?.request(request)?.image == data else { return }
            avatar = image
        }
    }
}

// UserAddressView.swift, eXsoria/XauXat 8d263036, AGPL-3.0-only.
// spaced4ndy, copyright © 2023 SimpleX Chat. Ver ios/NOTICE.md.
struct XauMyAddress: View {
    @ObservedObject var inbox: XauAddressInbox
    @EnvironmentObject private var profile: XauProfile
    @EnvironmentObject private var directory: XauConversations
    @Environment(\.scenePhase) private var scene
    @Environment(\.colorScheme) private var scheme
    @Environment(\.dismiss) private var dismiss
    @State private var problem: String?
    @State private var confirmation: Removal?
    @State private var selected: Selection?
    @State private var privateLink: PrivateLink?

    private struct PrivateLink: Identifiable {
        let id = UUID()
        let owner: UUID
        let chat: PairedConversation
    }
    private var palette: XauXatPalette { XauXatPalette(scheme) }

    private struct Selection: Identifiable {
        let id: String
        let owner: UUID
        let chat: PairedConversation
    }

    private struct Removal: Identifiable {
        let id: String
        let owner: UUID
        let address: Bool
    }

    var body: some View {
        XauXatSettingsList {
            if scene == .active, let owner = profile.slotID {
                if directory.access == nil {
                    Text("A ligação aos servidores está indisponível nesta versão.")
                } else if inbox.owner == owner, let status = inbox.status {
                    if !status.requests.isEmpty { requests(status, owner: owner) }
                    address(status, owner: owner)
                    if !inbox.connected || inbox.receivingIssue {
                        HStack {
                            Text("A restabelecer a ligação…").font(.footnote)
                            Spacer()
                            Button("Voltar a ligar") { Task { await directory.groups.retry() } }
                        }
                    }

                } else if problem == nil && inbox.warning == nil {
                    ProgressView("A abrir o endereço…")
                }
                if let issue = problem ?? inbox.warning {
                    Text(verbatim: issue).foregroundStyle(palette.danger).font(.footnote)
                    Button("Tentar novamente") { Task { await prepare() } }
                }
            }
        }
        .privacySensitive()
        .buttonStyle(.plain)
        .foregroundStyle(palette.ink)
        .overlay {
            if inbox.busy, scene == .active, profile.slotID == inbox.owner {
                ZStack {
                    if inbox.status?.link != nil {
                        Circle()
                            .fill(.white)
                            .opacity(0.7)
                            .frame(width: 56, height: 56)
                    }
                    ProgressView().scaleEffect(2)
                }
            }
        }
        .navigationBarHidden(false)
        .navigationTitle("O meu endereço")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: scene) { await prepare() }
        .onChange(of: profile.slotID) { _ in selected = nil; privateLink = nil; confirmation = nil; dismiss() }
        .onChange(of: scene) { if $0 != .active { confirmation = nil } }
        .sheet(item: $privateLink) { target in
            if let name = profile.name, target.owner == profile.slotID {
                XauNewChat(name: name, chat: target.chat, directory: directory, scan: false, creating: true) {
                    privateLink = nil
                }
                .task(id: scene) {
                    guard scene == .active, profile.slotID == target.owner else { return }
                    await directory.prepare(target.chat, profile: profile)
                }
            }
        }
        .sheet(item: $selected) { choice in
            XauAddressConsent(inbox: inbox, chat: choice.chat, request: choice.id, owner: choice.owner)
        }
        .alert(item: $confirmation) { removal in
            Alert(title: Text(removal.address ? "Apagar o endereço?" : "Recusar este pedido?"),
                  message: Text(removal.address
                       ? "Este endereço deixa de aceitar ligações e perdes os pedidos pendentes. As conversas existentes mantêm-se."
                       : "O pedido será removido sem enviar o teu perfil. A pessoa poderá voltar a pedir uma ligação."),
                  primaryButton: .destructive(Text(removal.address ? "Apagar" : "Recusar")) {
                      guard scene == .active, removal.owner == profile.slotID else { return }
                      apply(removal.address ? .delete(removal.id) : .decline(removal.id), owner: removal.owner)
                  }, secondaryButton: .cancel(Text("Cancelar")))
        }
    }

    private func prepare() async {
        guard scene == .active, directory.access != nil, let owner = profile.slotID else { return }
        problem = nil
        do { try await directory.groups.prepareAddress(for: owner) }
        catch {
            if scene == .active, owner == profile.slotID {
                problem = "Não foi possível abrir o endereço desta identidade."
            }
        }
    }

    private func apply(_ change: AddressInbox.Change, owner: UUID) {
        Task { @MainActor in
            guard scene == .active, owner == profile.slotID else { return }
            problem = nil
            await inbox.change(change, as: owner)
        }
    }

    @ViewBuilder private func address(_ state: AddressInbox, owner: UUID) -> some View {
        switch state.phase {
        case .absent:
            Section {
                Button {
                    apply(.create, owner: owner)
                } label: {
                    Label("Criar endereço XauXat", systemImage: "qrcode")
                }
                .disabled(!inbox.connected || inbox.busy)
                .accessibilityIdentifier("address.create")
            } header: {
                Text("Para as redes sociais").foregroundColor(palette.muted)
            } footer: {
                Text("Cada pessoa só recebe o teu perfil se aceitares o pedido.")
            }
            oneTimeLink(owner)
        case .active:
            if let link = state.link, let id = state.id {
                Section {
                    XauInviteCode(link: link)
                        .padding()
                        .accessibilityIdentifier("address.code")
                    ShareLink(item: link) {
                        Label("Partilhar endereço", systemImage: "square.and.arrow.up")
                    }
                    .disabled(inbox.busy)
                    .accessibilityIdentifier("address.share")
                    Button {
                        guard scene == .active, profile.slotID == owner, inbox.owner == owner,
                              inbox.status?.id == id, inbox.status?.link == link else { return }
                        UIPasteboard.general.setItems([["public.utf8-plain-text": link]],
                            options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)])
                    } label: {
                        Label("Copiar link", systemImage: "doc.on.doc")
                    }
                    .disabled(inbox.busy)
                    .accessibilityIdentifier("address.copy")
                } header: {
                    Text("Para as redes sociais").foregroundColor(palette.muted)
                } footer: {
                    Text("Podes partilhar este QR várias vezes. Toca no código para enviar a imagem.")
                }
                oneTimeLink(owner)
                Section {
                    Button(role: .destructive) {
                        confirmation = Removal(id: id, owner: owner, address: true)
                    } label: {
                        Label("Apagar endereço", systemImage: "trash")
                            .foregroundColor(.red)
                    }
                    .disabled(inbox.busy)
                    .accessibilityIdentifier("address.delete")
                }
            }
        case .revoking:
            Text("O endereço já foi desativado aqui. Falta confirmar a remoção no servidor.")
            if let id = state.id {
                XauXatPrimaryButton(label: "Remover do servidor", enabled: inbox.connected && !inbox.busy) {
                    apply(.revoke(id), owner: owner)
                }
            }
        }
    }

    private func oneTimeLink(_ owner: UUID) -> some View {
        Section {
            Button {
                guard scene == .active, profile.slotID == owner, inbox.owner == owner,
                      !directory.restoring, !inbox.busy else { return }
                guard let chat = directory.available() else {
                    problem = "Atingiste o limite de conversas. Cancela um convite para libertar espaço."
                    return
                }
                privateLink = PrivateLink(owner: owner, chat: chat)
            } label: {
                Label("Criar ligação de utilização única", systemImage: "link.badge.plus")
            }
            .disabled(inbox.busy || directory.restoring)
            .accessibilityIdentifier("address.privateLink")
        } header: {
            Text("Ou para partilhar em privado").foregroundColor(palette.muted)
        }
        Section {
            NavigationLink {
                XauAddressLearnMore()
                    .navigationTitle("Endereço ou ligação única?")
                    .navigationBarTitleDisplayMode(.inline)
            } label: {
                Label("Endereço XauXat ou ligação de utilização única?", systemImage: "info.circle")
            }
            .accessibilityIdentifier("address.learnMore")
        }
    }

    @ViewBuilder private func requests(_ state: AddressInbox, owner: UUID) -> some View {
        XauXatSectionTitle("PEDIDOS DE CONTACTO", palette: palette)
        ForEach(state.requests) { entry in
            XauXatSettingsCard(palette: palette) {
                HStack(spacing: 16) {
                    Button {
                        guard scene == .active, owner == profile.slotID, inbox.requestAvailable(entry.id, owner: owner)
                        else { return }
                        guard let chat = directory.available() else {
                            problem = "Atingiste o limite de conversas. Cancela um convite para libertar espaço."
                            return
                        }
                        selected = Selection(id: entry.id, owner: owner, chat: chat)
                    } label: {
                        HStack {
                            Image(systemName: "person.crop.circle")
                            Text(verbatim: ProfileName.singleLine(entry.name)).lineLimit(2)
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(palette.muted)
                        }
                        .contentShape(Rectangle())
                    }
                    .accessibilityIdentifier("address.request")
                    Button(role: .destructive) {
                        confirmation = Removal(id: entry.id, owner: owner, address: false)
                    } label: { Image(systemName: "xmark.circle").foregroundStyle(palette.danger) }
                    .accessibilityLabel("Recusar pedido")
                }
                .padding(16)
            }
        }
        .disabled(inbox.busy)
        if state.requests.count == 32 {
            Text("A caixa está cheia. Aceita ou recusa um pedido para continuar a receber.")
                .font(.footnote).foregroundStyle(palette.muted)
        }
    }
}

// UserAddressLearnMore.swift · eXsoria/XauXat 8d263036, AGPL-3.0-only.
// spaced4ndy, copyright © 2023 SimpleX Chat.
private struct XauAddressLearnMore: View {
    var body: some View {
        VStack {
            XauXatSettingsList {
                VStack(alignment: .leading, spacing: 12) {
                    (Text(Image(systemName: "envelope")).foregroundColor(.secondary) + Text(" ") +
                        Text("Partilhar o endereço publicamente").bold().font(.title2))
                    Text("Podes partilhar o teu endereço XauXat nas redes sociais.")
                    Text("Se apagares o endereço mais tarde, manténs os contactos que já tens.")

                    (Text(Image(systemName: "link.badge.plus")).foregroundColor(.secondary) + Text(" ") +
                        Text("Partilhar uma ligação de utilização única").font(.title2).bold())
                        .padding(.top)
                    Text("Uma ligação de utilização única só permite criar um contacto. Partilha-a pessoalmente ou numa mensagem privada.")

                    (Text(Image(systemName: "shield")).foregroundColor(.secondary) + Text(" ") +
                        Text("Segurança da ligação").font(.title2).bold())
                        .padding(.top)
                    Text("Para confirmar que a ligação é com a pessoa certa, comparem os códigos de segurança do contacto.")
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            Spacer()
        }
        .frame(maxHeight: .infinity, alignment: .top)
    }
}
