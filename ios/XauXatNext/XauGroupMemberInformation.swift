// GroupMemberInfoView, XauXat 370. JRoberts, © 2022 SimpleX Chat.
// AGPLv3. See ios/NOTICE.md and LICENSE.reference.
import SwiftUI

@MainActor
struct XauGroupMemberInformation: View {
    let room: String
    let peer: String
    let account: UUID
    @ObservedObject var groups: XauGroups
    @ObservedObject var profile: XauProfile
    @Environment(\.scenePhase) private var scene
    @State private var choice: GroupResponse.MemberChange?
    @State private var revoking: GroupInvitation.Revocation?
    @State private var issue: String?
    @State private var submitting = false
    @State private var unavailable = false

    private var current: GroupResponse.Member? {
        guard scene == .active, profile.slotID == account, account == groups.owner, groups.selected == room else {
            return nil
        }
        return groups.members.first { $0.id == peer && !$0.isMe }
    }

    var body: some View {
        XauXatSettingsList {
            if let member = current, let group = groups.room(room) {
                Section {
                    VStack(spacing: 12) {
                        XauXatAvatar(placement: .title, image: nil)
                        Text(verbatim: member.displayName).font(.title2.bold()).multilineTextAlignment(.center)
                        if let status = member.status { Text(verbatim: status).foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity).padding(.bottom, 8)
                    .listRowBackground(Color.clear)
                }
                Section {
                    info("Grupo", group.title)
                    if member.choices.isEmpty {
                        info("Função", member.roleName)
                    } else {
                        Picker("Alterar função", selection: Binding(
                            get: { member.role },
                            set: { role in
                                guard role != member.role, let value = GroupResponse.InviteRole(rawValue: role) else { return }
                                ask(.role(value), member)
                            })) {
                            Text(verbatim: member.roleName).tag(member.role)
                            ForEach(member.choices) { role in
                                Text(verbatim: role.title).tag(role.rawValue)
                            }
                        }
                        .pickerStyle(.menu)
                        .disabled(groups.busy || groups.failed || submitting)
                        .accessibilityIdentifier("group.member.role")
                    }
                    if member.isCreator { Text("Criador do grupo").foregroundStyle(.secondary) }
                    if member.phase == "offering" || member.inviteExpiresAt != nil {
                        info("Validade do convite", GroupInvitation.detail(member.inviteExpiresAt))
                    }
                }
                if let issue { Text(verbatim: issue).foregroundStyle(.secondary) }
                if member.revocable && !group.departing {
                    Section {
                        Button(role: .destructive) {
                            revoking = groups.revocation(for: member, in: room, account: account)
                        } label: { Label("Revogar convite", systemImage: "xmark.circle") }
                            .accessibilityIdentifier("group.member.revoke")
                            .disabled(groups.busy || groups.failed || submitting)
                    }
                }
                if member.removable {
                    Section {
                        Button(role: .destructive) { ask(.remove, member) } label: {
                            Label("Remover membro", systemImage: "trash")
                        }
                        .accessibilityIdentifier("group.member.remove")
                        .disabled(groups.busy || groups.failed || submitting)
                    }
                }
                if member.phase == "connected", member.removing != true {
                    Button { unavailable = true } label: { Label("Denunciar", systemImage: "flag") }
                }
            } else if scene == .active {
                Text("Este membro já não está disponível.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Membro")
        .navigationBarTitleDisplayMode(.inline)
        .privacySensitive()
        .xauUnavailable($unavailable)
        .alert(item: $choice, content: confirm)
        .confirmationDialog("Revogar convite?", isPresented: Binding(
            get: { revoking != nil && revoking?.member == current }, set: { if !$0 { revoking = nil } }
        ), titleVisibility: .visible, presenting: revoking) { target in
            Button("Revogar convite", role: .destructive) { revoke(target) }
            Button("Cancelar", role: .cancel) {}
        } message: { target in
            Text("O convite de «\(target.member.displayName)» deixa de permitir a entrada neste grupo. Para convidar novamente, terás de enviar outro convite.")
        }
        .onChange(of: scene) { if $0 != .active { clear() } }
        .onChange(of: profile.slotID) { _ in clear() }
        .onChange(of: groups.selected) { _ in clear() }
    }

    private func clear() { choice = nil; revoking = nil; issue = nil }

    private func revoke(_ target: GroupInvitation.Revocation) {
        guard !submitting, current == target.member else { return }
        submitting = true
        issue = nil
        Task { @MainActor in
            defer { submitting = false }
            guard target.member == current else { return }
            do { try await groups.revoke(target) }
            catch { issue = "Não foi possível revogar o convite. Confirma o estado do grupo." }
        }
    }

    private func info(_ title: LocalizedStringKey, _ value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(verbatim: value).multilineTextAlignment(.trailing).foregroundStyle(.secondary)
        }
    }

    private func ask(_ action: GroupResponse.MemberChange.Action, _ member: GroupResponse.Member) {
        guard !submitting, choice == nil, current == member,
              let value = groups.memberChange(action, for: member, in: room, account: account) else { return }
        issue = nil
        choice = value
    }

    private func confirm(_ value: GroupResponse.MemberChange) -> Alert {
        let name = value.member.displayName
        switch value.action {
        case .role(let role):
            return Alert(title: Text("Alterar a função no grupo?"),
                         message: Text("A função de \(name) vai mudar para \(role.title). Os membros do grupo serão avisados."),
                         primaryButton: .default(Text("Alterar")) { apply(value) },
                         secondaryButton: .cancel(Text("Cancelar")))
        case .remove:
            return Alert(title: Text("Remover membro?"),
                         message: Text("Remover \(name) deste grupo? As mensagens anteriores serão mantidas."),
                         primaryButton: .destructive(Text("Remover")) { apply(value) },
                         secondaryButton: .cancel(Text("Cancelar")))
        }
    }

    private func apply(_ value: GroupResponse.MemberChange) {
        guard !submitting, current == value.member, account == value.account, room == value.room else {
            issue = "Os dados do membro mudaram. Confirma novamente."
            return
        }
        submitting = true
        Task { @MainActor in
            defer { submitting = false }
            guard current == value.member else { return }
            do { try await groups.updateMember(value) }
            catch { issue = "Não foi possível concluir a alteração. Confirma o estado do grupo." }
        }
    }
}
