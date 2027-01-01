// eXsoria/XauXat 8d263036 · XauXatHomeView.swift · AGPL-3.0
// SharedVaultRow, XauXatNotesView and AddGroupView (370). See ios/NOTICE.md.
import Combine
import SwiftUI

func sharedVaultIssue(_ error: Error) -> String {
    switch error as? PairedFailure {
    case .blocked, .network: return "O Tor ainda não está ligado. Volta a tentar quando estiveres online."
    case .refused: return "O convite, o contacto ou o acesso ao cofre mudou."
    case .invalid: return "Verifica o nome do cofre ou o conteúdo da nota."
    case .full: return "O cofre está ocupado ou atingiu o limite."
    case .uncertain: return "Não foi possível confirmar a operação. Verifica o cofre antes de tentar novamente."
    default: return "Não foi possível concluir a operação. Volta a abrir o cofre."
    }
}

@MainActor
struct XauSharedVaultList: View {
    let owner: UUID
    @ObservedObject var profile: XauProfile
    @ObservedObject var directory: XauConversations
    @ObservedObject var groups: XauGroups
    @ObservedObject var vaults: XauSharedVaults
    @ObservedObject var plus = XauXatPlusEntitlements.shared
    let palette: XauXatPalette
    @Environment(\.scenePhase) private var scene
    @State private var creating = false
    @State private var opening = false
    @State private var created: String?
    @State private var gate: XauVaultGate?
    @State private var issue: String?
    @State private var view = UUID()

    private var active: Bool { scene == .active && profile.slotID == owner && vaults.current(owner) }

    var body: some View {
        VStack(spacing: 4) {
            if active {
                VStack(spacing: 0) {
                    ForEach(directory.sessions, id: \.subscriptionID) { chat in
                        XauVaultInvitations(owner: owner, profile: profile, chat: chat, vaults: vaults, palette: palette)
                    }
                }
                ForEach(vaults.rooms) { room in
                    Button { open(room.id) } label: {
                        SharedVaultLabel(title: room.title, detail: "Cofre partilhado", palette: palette)
                    }
                    .accessibilityIdentifier("xauxat.vault.shared")
                    .disabled(opening || vaults.busy)
                }
            }
            Button { creating = true } label: {
                HStack {
                    Label("Criar cofre partilhado", systemImage: "person.2.badge.plus")
                    Spacer()
                    Text(verbatim: "Plus").font(.caption.bold()).foregroundStyle(palette.muted)
                }
                .font(.headline).padding(.vertical, 16)
            }
            .accessibilityIdentifier("xauxat.vault.createShared")
            .disabled(!active || opening || groups.opening || vaults.busy)
            if !plus.isAuthorized(for: .sharedVaults) {
                Text("Os cofres partilhados requerem XauXat Plus.").font(.footnote)
            } else if (groups.failed || vaults.failed) && groups.owner == owner {
                Button("Não foi possível ler os cofres. Tentar novamente") { Task { await groups.retry() } }
                    .font(.footnote).foregroundStyle(palette.danger)
            } else if !active && !directory.restoring {
                Text("A ligação aos servidores está indisponível.").font(.footnote).foregroundStyle(palette.muted)
            }
            if let issue { Text(verbatim: issue).font(.footnote).foregroundStyle(palette.danger) }
        }
        .privacySensitive()
        .sheet(isPresented: $creating, onDismiss: {
            if let created { self.created = nil; open(created) }
        }) {
            XauCreateSharedVault(owner: owner, profile: profile, vaults: vaults) { id in
                created = id
                creating = false
            }
        }
        .sheet(item: $gate) { item in
            XauSharedVaultSheet(gate: item, vaults: vaults, profile: profile, directory: directory, groups: groups)
                .environmentObject(profile)
        }
        .onChange(of: active) { if !$0 { close() } }
        .onDisappear(perform: close)
    }

    private func open(_ id: String) {
        guard active, !opening, gate == nil, !creating, !vaults.busy else { return }
        let token = view
        issue = nil
        opening = true
        Task {
            defer { if token == view { opening = false } }
            do {
                let next = try await vaults.challenge(id, profile: profile)
                guard active, token == view, gate == nil else { vaults.close(next); return }
                gate = next
            } catch {
                if active, token == view { issue = sharedVaultIssue(error) }
            }
        }
    }

    private func close() {
        if let gate { vaults.close(gate) }
        gate = nil
        view = UUID()
        creating = false
        created = nil
        opening = false
        issue = nil
    }
}

private struct SharedVaultLabel: View {
    let title: String
    let detail: String
    let palette: XauXatPalette
    var invitation = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "person.2.fill").foregroundStyle(palette.ink).frame(width: 44, height: 44).background(palette.raised, in: Circle())
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: title).font(.headline).foregroundStyle(palette.ink).lineLimit(1)
                Text(verbatim: detail).font(.caption).foregroundStyle(palette.muted)
            }
            Spacer()
            Image(systemName: invitation ? "person.badge.plus" : "lock.fill").foregroundStyle(palette.muted)
        }
        .padding(.vertical, 10).contentShape(Rectangle())
    }
}

/// Read only the local inbox of this already open, eligible contact. A direct
/// refresh also fires for invitations that have no visible conversation row.
@MainActor
private struct XauVaultInvitations: View {
    struct Selection {
        let offer: GroupResponse.Offer
        let identity: DirectIdentity
        let name: String?
    }
    let owner: UUID
    @ObservedObject var profile: XauProfile
    @ObservedObject var chat: PairedConversation
    @ObservedObject var vaults: XauSharedVaults
    let palette: XauXatPalette
    @State private var token = UUID()
    @State private var identity: DirectIdentity?
    @State private var offers: [GroupResponse.Offer] = []
    @State private var prompt: Selection?
    @State private var issue: String?
    @State private var pending: PersonalVault.Scope?

    private var source: DirectIdentity? {
        guard profile.slotID == owner, vaults.current(owner) else { return nil }
        return chat.groupContact(for: owner)?.identity
    }

    var body: some View {
        VStack(spacing: 4) {
            if let identity, identity == source {
                ForEach(offers) { offer in
                    Button {
                        prompt = Selection(offer: offer, identity: identity, name: profile.name.flatMap(GroupResponse.cleanName))
                    } label: {
                        SharedVaultLabel(title: offer.name ?? "Convite para cofre partilhado",
                                         detail: "Convite de \(chat.snapshot?.contactName ?? "contacto")",
                                         palette: palette, invitation: true)
                    }
                    .accessibilityIdentifier("xauxat.vault.invitation")
                    .disabled(vaults.busy || pending != nil)
                }
                if let issue { Text(verbatim: issue).font(.footnote).foregroundStyle(palette.danger) }
            }
        }
        .task(id: token) { await refresh() }
        .onReceive(chat.$snapshot.dropFirst().throttle(for: .seconds(1), scheduler: RunLoop.main, latest: true)) { _ in
            token = UUID()
        }
        .onChange(of: source) { _ in token = UUID(); prompt = nil }
        .onDisappear { pending?.view.revoke(); pending = nil; offers = []; prompt = nil }
        .confirmationDialog("Convite para cofre partilhado", isPresented: Binding(
            get: { prompt != nil && prompt?.identity == source }, set: { if !$0 { prompt = nil } }
        ), titleVisibility: .visible, presenting: prompt) { selected in
            if selected.offer.available, selected.name != nil, selected.offer.role == "member" {
                Button(selected.offer.approved ? "Retomar adesão" : "Entrar no cofre partilhado") {
                    decide(selected, joining: true)
                }
            }
            if !selected.offer.approved {
                Button("Recusar convite", role: .destructive) { decide(selected, joining: false) }
            }
            Button("Cancelar", role: .cancel) {}
        } message: { selected in
            if let name = selected.name {
                Text("Entrar em «\(selected.offer.name ?? "Cofre partilhado")» como «\(name)»? \(SharedVault.notice)")
            } else { Text("Define um nome de perfil válido com até 50 caracteres para entrar no cofre.") }
        }
    }

    private func refresh() async {
        guard let source else { offers = []; identity = nil; return }
        do {
            let next = try await vaults.invitations(chat, owner: owner)
            guard !Task.isCancelled, source == self.source else { return }
            identity = source
            offers = next
            if let prompt, !offers.contains(prompt.offer) { self.prompt = nil }
        } catch { /* Keep a visible invitation on a transient local read failure. */ }
    }

    private func decide(_ choice: Selection, joining: Bool) {
        guard pending == nil, choice.identity == source, offers.contains(choice.offer),
              let account = try? profile.vaultPermit(for: owner) else { return }
        let scope = PersonalVault.Scope(owner: owner, account: account)
        pending = scope
        issue = nil
        Task {
            defer { scope.view.revoke(); pending = nil; token = UUID() }
            do {
                try await vaults.decide(choice.offer, from: chat, identity: choice.identity, joining: joining,
                                        name: choice.name, profile: profile, scope: scope)
            } catch {
                if choice.identity == source { issue = sharedVaultIssue(error) }
            }
        }
    }
}

@MainActor
// XauXat 8d263036 · NewChat/AddGroupView.swift (AGPL-3.0).
private struct XauCreateSharedVault: View {
    let owner: UUID
    @ObservedObject var profile: XauProfile
    @ObservedObject var vaults: XauSharedVaults
    let finish: (String?) -> Void
    @State private var title = ""
    @State private var acknowledged = false
    @State private var issue: String?
    @State private var pending: PersonalVault.Scope?
    @FocusState private var focused: Bool
    private var name: String? { profile.name.flatMap(GroupResponse.cleanName) }
    private var enabled: Bool {
        profile.slotID == owner && vaults.current(owner) && !vaults.busy && pending == nil &&
        acknowledged && name != nil && GroupResponse.cleanName(title) != nil
    }

    var body: some View {
        NavigationView {
            XauXatSettingsList {
                Image(systemName: "person.2.circle.fill")
                    .resizable().scaledToFit().frame(height: 128)
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 0, trailing: 0))
                Section {
                    ZStack(alignment: .leading) {
                        if !title.isEmpty && GroupResponse.cleanName(title) == nil {
                            Image(systemName: "exclamationmark.circle").foregroundColor(.red)
                                .accessibilityLabel("Nome inválido")
                        } else {
                            Image(systemName: "pencil").foregroundColor(.secondary)
                        }
                        TextField("Nome do cofre", text: $title)
                            .padding(.leading, 36)
                            .focused($focused)
                            .submitLabel(.continue)
                            .onSubmit { if enabled { create() } }
                            .accessibilityIdentifier("vault.shared.name")
                    }
                    Text(verbatim: SharedVault.notice).font(.callout)
                    Toggle("Compreendo", isOn: $acknowledged)
                        .accessibilityIdentifier("vault.shared.acknowledge")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if let name { Text("Os membros vão ver o teu nome «\(name)».") }
                        else { Text("Define um nome de perfil válido com até 50 caracteres.") }
                        Text("Totalmente descentralizado e visível apenas para os membros.")
                        if let issue { Text(verbatim: issue).foregroundStyle(.red) }
                    }
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .onTapGesture { focused = false }
                }
            }
            .navigationTitle("Criar cofre partilhado")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { finish(nil) }.disabled(pending != nil)
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                XauXatPrimaryButton(label: "Criar cofre partilhado", enabled: enabled, action: create)
                    .padding(.horizontal, 22).padding(.vertical, 12)
                    .background(.regularMaterial)
                    .accessibilityIdentifier("vault.shared.create")
            }
        }
        .navigationViewStyle(.stack)
        .interactiveDismissDisabled(pending != nil)
        .privacySensitive()
        .task {
            do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
            if !Task.isCancelled && title.isEmpty { focused = true }
        }
        .onDisappear { pending?.view.revoke(); pending = nil; title = "" }
    }

    private func create() {
        guard enabled, let name, let account = try? profile.vaultPermit(for: owner) else { return }
        let scope = PersonalVault.Scope(owner: owner, account: account)
        pending = scope
        let value = title
        issue = nil
        Task {
            defer { scope.view.revoke(); pending = nil }
            do {
                let id = try await vaults.create(value, name: name, profile: profile, scope: scope)
                guard profile.slotID == owner, (try? scope.check()) != nil else { return }
                finish(id)
            } catch {
                if (try? scope.check()) != nil { issue = sharedVaultIssue(error) }
            }
        }
    }
}
