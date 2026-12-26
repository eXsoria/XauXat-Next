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

/// The original has no personal address, so nothing offers to create one.
/// An address made by an earlier build still answers on the server: its
/// owner keeps a way to see it, answer its requests and remove it.
struct XauExistingAddressRow: View {
    @ObservedObject var inbox: XauAddressInbox
    @EnvironmentObject private var profile: XauProfile
    @Environment(\.colorScheme) private var scheme

    static func shows(_ status: AddressInbox?, owned: Bool) -> Bool {
        guard owned, let status else { return false }
        return status.phase != .absent || !status.requests.isEmpty
    }

    var body: some View {
        if Self.shows(inbox.status, owned: inbox.owner == profile.slotID) {
            NavigationLink { XauMyAddress(inbox: inbox) } label: {
                XauXatSettingsRow(palette: XauXatPalette(scheme), symbol: "at", title: "O meu endereço")
            }
            .accessibilityIdentifier("settings.address")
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
        XauXatSettingsPage(spacing: 16) {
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
                    if inbox.busy { ProgressView() }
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
        .navigationBarHidden(false)
        .navigationTitle("O meu endereço")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: scene) { await prepare() }
        .onChange(of: profile.slotID) { _ in selected = nil; confirmation = nil; dismiss() }
        .onChange(of: scene) { if $0 != .active { confirmation = nil } }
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
            Text("Um endereço permite que várias pessoas te peçam uma ligação. Cada pessoa só recebe o teu perfil se aceitares o pedido.")
                .fixedSize(horizontal: false, vertical: true)
            XauXatPrimaryButton(label: "Criar endereço", enabled: inbox.connected && !inbox.busy) {
                apply(.create, owner: owner)
            }
            .accessibilityIdentifier("address.create")
            Text("Para uma única pessoa, podes continuar a usar o código QR privado em Nova conversa.")
                .font(.footnote).foregroundStyle(palette.muted)
        case .active:
            if let link = state.link, let id = state.id {
                XauXatSectionTitle("ENDEREÇO DE CONTACTO", palette: palette)
                XauInviteCode(link: link)
                    .frame(maxWidth: 360).padding(10).background(.white, in: RoundedRectangle(cornerRadius: 16))
                    .frame(maxWidth: .infinity)
                    .accessibilityIdentifier("address.code")
                Text("Podes partilhar este QR várias vezes. Toca no código para enviar a imagem.")
                    .font(.footnote).foregroundStyle(palette.muted)
                XauXatPrimaryButton(label: "Copiar link", enabled: !inbox.busy) {
                    guard scene == .active, profile.slotID == owner, inbox.owner == owner,
                          inbox.status?.id == id, inbox.status?.link == link else { return }
                    UIPasteboard.general.setItems([["public.utf8-plain-text": link]],
                          options: [.localOnly: true, .expirationDate: Date().addingTimeInterval(300)])
                }
                .accessibilityIdentifier("address.copy")
                Button("Apagar endereço", role: .destructive) {
                    confirmation = Removal(id: id, owner: owner, address: true)
                }
                .foregroundStyle(palette.danger).frame(maxWidth: .infinity)
                .disabled(inbox.busy).accessibilityIdentifier("address.delete")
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
