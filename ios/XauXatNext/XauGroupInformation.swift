// 2026-12-23 · GroupChatInfoView and AddGroupMembersView, XauXat 370.
// https://github.com/eXsoria/XauXat/tree/b69f3e3b6e8fda140dc2ffae0548fd6814c68ddf/apps/ios/Shared/Views/Chat/Group
// JRoberts, copyright © 2022 SimpleX Chat. AGPLv3. See ios/NOTICE.md and LICENSE.reference.
import SwiftUI

struct XauGroupInformation: View {
    let id: String
    @ObservedObject var groups: XauGroups
    @ObservedObject var directory: XauConversations
    @ObservedObject var profile: XauProfile
    let finish: () -> Void
    @Environment(\.scenePhase) private var scene
    @Environment(\.colorScheme) private var scheme
    @State private var query = ""
    @State private var inbox: XauGroupReportSheet?

    private var members: [GroupResponse.Member] {
        groups.members
            .filter { query.isEmpty || $0.displayName.localizedCaseInsensitiveContains(query) }
            .sorted {
                if $0.isMe != $1.isMe { return $0.isMe }
                if $0.isCreator != $1.isCreator { return $0.isCreator }
                return $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending
            }
    }

    var body: some View {
        XauXatSettingsList {
            if scene == .active, groups.selected == id, let owner = profile.slotID,
               owner == groups.owner, let room = groups.room(id) {
                header(room)
                if room.textOnly {
                    Section {
                        Label("Cifragem clássica", systemImage: "lock.shield")
                    } footer: {
                        Text("Este grupo da versão 0.0.1 usa cifragem clássica, sem proteção pós-quântica. Podes ler mensagens e abrir ficheiros recebidos. O envio está limitado a texto e depende da tua função. As conversas privadas mantêm a sua proteção.")
                    }
                } else if let target = groups.policy, target.account == owner, target.room == id, !room.departing {
                    Section {
                        if !target.original.welcome.isEmpty || room.role == "owner" {
                            NavigationLink {
                                XauGroupPolicyView(.welcome, target: target, groups: groups, profile: profile)
                            } label: {
                                Label(target.original.welcome.isEmpty ? "Adicionar mensagem de boas-vindas" :
                                        "Mensagem de boas-vindas", systemImage: "message")
                            }
                        }
                        NavigationLink {
                            XauGroupPolicyView(.permissions, target: target, groups: groups, profile: profile)
                        } label: {
                            Label("Preferências do grupo", systemImage: "slider.horizontal.3")
                        }
                    }
                }
                if let scope = groups.reportScope, scope.room == id, scope.account == owner {
                    Section {
                        if groups.supportScope == scope {
                            Button {
                                guard scene == .active, groups.supportScope == scope else { return }
                                inbox = .init(scope: scope, kind: .memberSupport)
                            } label: {
                                HStack {
                                    Label(scope.supportTitle, systemImage: "bubble.left.and.bubble.right")
                                    Spacer()
                                    if let unread = groups.supportUnread, unread > 0 {
                                        Text("\(unread)").font(.caption.bold()).foregroundStyle(Color.accentColor)
                                    }
                                }
                            }
                            .accessibilityIdentifier("group.info.memberSupport")
                        }
                        Button {
                            guard scene == .active, groups.reportScope == scope else { return }
                            inbox = .init(scope: scope, kind: .inbox)
                        } label: { Label(scope.title, systemImage: "flag") }
                    }
                }
                if room.mayInvite || room.hasBatch || groups.pendingInvite(in: id) != nil {
                    Section {
                        NavigationLink {
                            XauInviteGroupMember(id: id, groups: groups, directory: directory,
                                                 profile: profile, finish: finish)
                        } label: {
                            Label(room.hasBatch ? "Convites em espera" : groups.pendingInvite(in: id) != nil ? "Retomar convite" : "Adicionar membros",
                                  systemImage: "person.badge.plus")
                        }
                    }
                }
                Section {
                    if groups.members.count > 6 {
                        TextField("Pesquisar membros", text: $query)
                    }
                    ForEach(members) { member in
                        if member.isMe {
                            memberRow(member)
                        } else {
                            NavigationLink {
                                XauGroupMemberInformation(room: id, peer: member.id, account: owner,
                                                          groups: groups, profile: profile)
                            } label: { memberRow(member) }
                        }
                    }
                    if members.isEmpty {
                        Text(query.isEmpty ? "Sem informação dos membros." : "Sem resultados.")
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("Membros")
                } footer: {
                    if let count = room.pendingCount, count > 0 {
                        Text(count == 1 ? "1 ligação pendente" : "\(count) ligações pendentes")
                    }
                }
            } else if scene == .active {
                ProgressView()
            }
        }
        .navigationTitle("Informação do grupo")
        .modifier(XauGroupReportPresenter(groups: groups, directory: directory, profile: profile, sheet: $inbox))
        .onDisappear { inbox?.permit.revoke(); inbox = nil }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) { Button("Concluir", action: finish) }
        }
        .interactiveDismissDisabled(groups.busy)
        .privacySensitive()
    }

    private func header(_ room: GroupResponse.Room) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "person.2.circle.fill")
                .resizable().scaledToFit().frame(width: 128, height: 128)
                .foregroundStyle(XauXatPalette(scheme).raised)
                .accessibilityHidden(true)
            Text(verbatim: room.title).font(.title2.bold()).multilineTextAlignment(.center)
            Text(verbatim: room.detail).foregroundStyle(.secondary)
            if let target = groups.policy, target.room == id, target.account == profile.slotID {
                if !target.original.shortDescription.isEmpty {
                    Text(verbatim: target.original.shortDescription).multilineTextAlignment(.center)
                }
                if !room.textOnly && room.role == "owner" && !room.departing {
                    NavigationLink {
                        XauGroupPolicyView(.profile, target: target, groups: groups, profile: profile)
                    } label: {
                        Text("Editar perfil do grupo").foregroundStyle(Color.accentColor)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity).padding(.bottom, 8)
        .listRowBackground(Color.clear)
    }

    private func memberRow(_ member: GroupResponse.Member) -> some View {
        HStack(spacing: 12) {
            XauXatAvatar(placement: .title, image: nil)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: member.displayName).lineLimit(1)
                if let status = member.status {
                    Text(verbatim: status).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 3) {
                Text(verbatim: member.roleName).font(.subheadline)
                if member.isCreator { Text("Criador").font(.caption) }
            }.foregroundStyle(.secondary)
        }.accessibilityElement(children: .combine)
    }
}
