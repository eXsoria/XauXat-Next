import SwiftUI

@MainActor
struct SharedVaultMembers: View {
    private struct Invitation {
        let contact: UUID
        let identity: DirectIdentity
        let name: String
        let number: Int
        let retry: Bool
    }

    let gate: XauVaultGate
    @ObservedObject var vaults: XauSharedVaults
    @ObservedObject var directory: XauConversations
    @ObservedObject var groups: XauGroups
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var invitation: Invitation?
    @State private var removal: GroupResponse.MemberChange?
    @FocusState private var searching: Bool
    @Environment(\.colorScheme) private var scheme
    @State private var query = ""
    @State private var issue: String?

    private var room: SharedVault.Room? { vaults.room(gate.room) }
    private var active: Bool { scene == .active && gate.granted && gate.current(gate.request) && vaults.ready }
    private var retry: Bool { room?.mayResume(vaults.members) == true }
    private var mayInvite: Bool { room?.mayInvite == true || retry }
    private var candidates: [PairedConversation] {
        directory.sessions.filter {
            $0.groupContact(for: gate.scope.owner) != nil &&
            (query.isEmpty || $0.snapshot?.contactName.localizedCaseInsensitiveContains(query) == true)
        }
    }

    var body: some View {
        NavigationView {
            XauXatSettingsList {
                if active {
                    Section {
                        ForEach(vaults.members) { member in
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: member.displayName)
                                    Text(verbatim: status(member)).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if room?.role == "owner", let choice = GroupResponse.MemberChange(
                                    account: gate.scope.owner, room: gate.room, session: gate.id,
                                    member: member, action: .remove
                                ) {
                                    Button(role: .destructive) { removal = choice } label: {
                                        Image(systemName: "person.crop.circle.badge.minus").frame(width: 44, height: 44)
                                    }
                                    .accessibilityLabel("Remover membro")
                                    .disabled(vaults.busy || vaults.failed)
                                }
                            }
                        }
                    } header: { Text("Membros do cofre") } footer: { Text(verbatim: SharedVault.notice) }
                    if mayInvite {
                        let palette = XauXatPalette(scheme)
                        vaultSearchField(text: $query, focussed: $searching, palette.ink, palette.muted)
                        inviteSection
                    }
                    if let issue { Text(verbatim: issue).font(.footnote).foregroundStyle(.red) }
                    if vaults.busy { ProgressView() }
                }
            }
            .navigationTitle("Cofre partilhado")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Concluir") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
        .privacySensitive()
        .onChange(of: active) { if !$0 { dismiss() } }
        .confirmationDialog("Remover do cofre?", isPresented: Binding(
            get: { removal.map(valid) == true }, set: { if !$0 { removal = nil } }
        ), titleVisibility: .visible, presenting: removal) { choice in
            Button("Remover membro", role: .destructive) { remove(choice) }
            Button("Cancelar", role: .cancel) {}
        } message: { choice in
            Text("«\(choice.member.displayName)» deixa de receber novas notas. As cópias anteriores podem ficar no dispositivo dessa pessoa.")
        }
        .confirmationDialog("Convite para cofre partilhado", isPresented: Binding(
            get: { invitation.flatMap(contact) != nil }, set: { if !$0 { invitation = nil } }
        ), titleVisibility: .visible, presenting: invitation) { choice in
            Button(choice.retry ? "Retomar convite" : "Enviar convite") { invite(choice) }
            Button("Cancelar", role: .cancel) {}
        } message: { choice in
            Text("Convidar «\(choice.name)» (#\(choice.number)) para «\(room?.title ?? "este cofre")» como membro? \(SharedVault.notice)")
        }
    }

    private var inviteSection: some View {
        Section {
            ForEach(candidates, id: \.subscriptionID) { chat in
                if let identity = chat.groupContact(for: gate.scope.owner)?.identity, let name = chat.snapshot?.contactName {
                    Button {
                        invitation = Invitation(contact: chat.subscriptionID, identity: identity, name: name,
                                                number: chat.localNumber, retry: retry)
                    } label: {
                        HStack {
                            Text(verbatim: name)
                            Spacer()
                            XauContactNumber(number: chat.localNumber)
                            Image(systemName: "person.badge.plus")
                        }
                    }
                    .disabled(!groups.connected || vaults.busy || vaults.failed)
                }
            }
            if candidates.isEmpty { Text("Não foram encontrados contactos disponíveis.").foregroundStyle(.secondary) }
        } header: {
            Text(retry ? "Seleciona o contacto do convite anterior" : "Convidar membros")
        } footer: {
            if !groups.connected { Button("A ligar ao Tor… Tentar novamente") { Task { await groups.retry() } } }
        }
    }

    private func status(_ member: GroupResponse.Member) -> String {
        switch member.phase {
        case "left": return "Saiu do cofre"
        case "removed": return "Removido do cofre"
        default: return member.status ?? member.roleName
        }
    }

    private func valid(_ selection: GroupResponse.MemberChange) -> Bool {
        active && room?.role == "owner" &&
        selection.matches(account: gate.scope.owner, room: gate.room, session: gate.id, members: vaults.members)
    }

    private func contact(_ choice: Invitation) -> PairedConversation? {
        guard active, mayInvite, retry == choice.retry else { return nil }
        return directory.sessions.first {
            $0.subscriptionID == choice.contact && $0.localNumber == choice.number &&
            $0.snapshot?.contactName == choice.name && $0.groupContact(for: gate.scope.owner)?.identity == choice.identity
        }
    }

    private func invite(_ choice: Invitation) {
        guard !vaults.busy else { return }
        issue = nil
        Task {
            guard let chat = contact(choice) else { return }
            do { try await vaults.invite(chat, identity: choice.identity, retry: choice.retry, gate: gate) }
            catch { if active { issue = sharedVaultIssue(error) } }
        }
    }

    private func remove(_ choice: GroupResponse.MemberChange) {
        guard !vaults.busy, valid(choice) else { return }
        issue = nil
        Task {
            do { try await vaults.remove(choice, gate: gate) }
            catch { if active { issue = sharedVaultIssue(error) } }
        }
    }
}

// eXsoria/XauXat 8d263036 · Chat/Group/AddGroupMembersView.swift · AGPL-3.0
private func vaultSearchField(text: Binding<String>, focussed: FocusState<Bool>.Binding, _ onBackgroundColor: Color, _ secondaryColor: Color) -> some View {
    HStack {
        Image(systemName: "magnifyingglass")
            .resizable()
            .scaledToFit()
            .frame(height: 20)
            .padding(.trailing, 10)
        TextField("Pesquisar", text: text)
            .focused(focussed)
            .foregroundColor(onBackgroundColor)
            .frame(maxWidth: .infinity)
            .autocorrectionDisabled(true)
        Image(systemName: "xmark.circle.fill")
            .resizable()
            .scaledToFit()
            .opacity(text.wrappedValue == "" ? 0 : 1)
            .frame(height: 20)
            .onTapGesture {
                text.wrappedValue = ""
                focussed.wrappedValue = false
            }
    }
    .foregroundColor(secondaryColor)
    .frame(height: 36)
}
