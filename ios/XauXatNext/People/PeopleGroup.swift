// UI adapted 2026-12-21 from XauXat 141caa446 (368), GroupChatInfoView,
// AddGroupMembersView and GroupMemberInfoView. See ios/LICENSE.reference and People.md.

import SwiftUI

struct PeopleGroup: View {
    @Binding var inbox: DemoInbox
    @Binding var thread: DemoThread

    var body: some View {
        Section {
            if thread.canEditGroupProfile {
                NavigationLink("Perfil e mensagem de boas-vindas") { PeopleGroupProfile(thread: $thread) }
            }
            if thread.people.mayInvite {
                NavigationLink("Convidar membros") { PeopleAddMembers(inbox: $inbox, thread: $thread) }
                NavigationLink("Convites do grupo") { PeopleAccess(inbox: $inbox, groupID: thread.id) }
            }
            if thread.people.channel {
                NavigationLink("Ligação do canal") {
                    XauXatSettingsPage { PeopleQR(payload: "CANAL-DEMO-" + thread.id) }
                        .navigationTitle("Ligação do canal")
                }
            } else {
                NavigationLink("Apoio a membros") { PeopleSupport(thread: $thread) }
                if thread.people.role.moderates {
                    NavigationLink("Denúncias") {
                        XauXatSettingsList {
                            if thread.people.reports.isEmpty { Text("Sem denúncias") }
                            ForEach(thread.people.reports.indices, id: \.self) { i in Text(thread.people.reports[i]) }
                        }
                        .navigationTitle("Denúncias")
                    }
                }
            }
        }
        Section(thread.people.channel ? "Proprietários e colaboradores" : "Membros") {
            HStack {
                Text("Tu")
                Spacer()
                Text(thread.people.role.title(channel: thread.people.channel)).foregroundStyle(.secondary)
            }
            ForEach(thread.people.members) { member in
                NavigationLink {
                    PeopleMemberDetail(thread: $thread, id: member.id)
                } label: {
                    HStack(spacing: 12) {
                        XauXatAvatar(name: member.name, size: 36)
                        VStack(alignment: .leading) {
                            Text(member.name)
                            Text(subtitle(member)).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        }
    }

    private func subtitle(_ member: PeopleMember) -> String {
        if member.blocked { return "Bloqueado" }
        if member.pending { return "Convite pendente" }
        return member.role.title(channel: thread.people.channel)
    }
}

private struct PeopleGroupProfile: View {
    @Binding var thread: DemoThread
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var welcome = ""
    private var cleaned: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        XauXatSettingsList {
            Section("Nome") { TextField("Nome do grupo", text: $name) }
            Section("Mensagem de boas-vindas") { TextEditor(text: $welcome).frame(minHeight: 116) }
        }
        .navigationTitle("Perfil do grupo")
        .disabled(!thread.canEditGroupProfile)
        .onAppear {
            name = thread.name
            welcome = thread.bio
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Guardar") {
                    if thread.saveGroupProfile(cleaned, welcome: welcome) { dismiss() }
                }
                .disabled(cleaned.isEmpty || cleaned.count > 64 || !thread.canEditGroupProfile)
            }
        }
    }
}

private struct PeopleAddMembers: View {
    @Binding var inbox: DemoInbox
    @Binding var thread: DemoThread
    @State private var chosen = Set<String>()
    @State private var role: PeopleRole = .member
    @Environment(\.dismiss) private var dismiss

    private var candidates: [DemoThread] {
        inbox.matching(.direct, search: "").filter { contact in
            !contact.isLocked && !contact.isBlocked && !thread.people.members.contains { $0.id == contact.id }
        }
    }
    private var available: Int {
        let reserved = inbox.peopleInvites.filter { $0.groupID == thread.id && $0.refusal(at: Date()) == nil }
            .reduce(0) { $0 + $1.limit - $1.uses }
        return max(0, thread.people.available - reserved)
    }
    private var canInvite: Bool {
        !chosen.isEmpty && chosen.count <= available && chosen.isSubset(of: Set(candidates.map(\.id)))
            && thread.people.mayInvite && (thread.people.role.manages || role == .member)
    }

    var body: some View {
        XauXatSettingsList {
            if thread.people.role.manages {
                Picker("Papel", selection: $role) {
                    ForEach(PeopleRole.allCases.filter { $0 != .owner && ($0 != .admin || thread.people.role == .owner) }, id: \.self) {
                        Text(LocalizedStringKey($0.rawValue))
                    }
                }
            }
            Section {
                if candidates.isEmpty { Text("Nenhum contacto disponível") }
                ForEach(candidates) { contact in
                    Button {
                        if chosen.contains(contact.id) { chosen.remove(contact.id) }
                        else { chosen.insert(contact.id) }
                    } label: {
                        HStack {
                            Text(contact.name)
                            Spacer()
                            Image(systemName: chosen.contains(contact.id) ? "checkmark.circle.fill" : "circle")
                        }
                    }
                    .disabled(chosen.count >= available && !chosen.contains(contact.id))
                }
            } footer: { Text("Vagas disponíveis: \(available). Os convites não serão enviados.") }
        }
        .navigationTitle("Convidar membros")
        .safeAreaInset(edge: .bottom) {
            XauXatPrimaryButton(label: "Convidar", enabled: canInvite) {
                guard canInvite else { return }
                let additions = candidates.filter { chosen.contains($0.id) }.map {
                    PeopleMember(id: $0.id, name: $0.name, role: role, pending: true)
                }
                thread.people.members.append(contentsOf: additions)
                dismiss()
            }
            .padding(22)
        }
    }
}

private struct PeopleMemberDetail: View {
    @Binding var thread: DemoThread
    let id: String
    @State private var removing = false
    @Environment(\.dismiss) private var dismiss

    private var member: PeopleMember? { thread.people.members.first { $0.id == id } }
    private var canManage: Bool {
        guard let member else { return false }
        let role = thread.people.role
        return !thread.people.left && role.manages && member.role != .owner && (role == .owner || member.role != .admin)
    }

    private func change(_ update: (inout PeopleMember) -> Void) {
        guard canManage, let index = thread.people.members.firstIndex(where: { $0.id == id }) else { return }
        update(&thread.people.members[index])
    }

    var body: some View {
        XauXatSettingsList {
            if let member {
                HStack(spacing: 16) {
                    XauXatAvatar(name: member.name, size: 64)
                    Text(member.name).font(.headline)
                }
                if canManage {
                    Picker("Papel", selection: Binding(get: { self.member?.role ?? member.role }, set: { role in
                        change { $0.role = role }
                    })) {
                        ForEach(PeopleRole.allCases.filter { $0 != .owner && ($0 != .admin || thread.people.role == .owner) }, id: \.self) {
                            Text(LocalizedStringKey($0.rawValue))
                        }
                    }
                    if member.pending {
                        Button("Simular aceitação") { change { $0.pending = false } }
                    } else {
                        Button(member.blocked ? "Desbloquear" : "Bloquear para todos") { change { $0.blocked.toggle() } }
                    }
                    Button("Remover membro", role: .destructive) { removing = true }
                } else { Text(member.role.title(channel: thread.people.channel)) }
                NavigationLink("Denunciar") { PeopleReport(thread: $thread, target: member.name) }
            }
        }
        .navigationTitle("Membro")
        .alert("Remover membro?", isPresented: $removing) {
            Button("Remover", role: .destructive) {
                guard canManage else { return }
                thread.people.members.removeAll { $0.id == id }
                dismiss()
            }
            Button("Cancelar", role: .cancel) {}
        }
    }
}

private struct PeopleSupport: View {
    @Binding var thread: DemoThread
    var body: some View {
        XauXatSettingsList {
            if thread.people.role.moderates {
                let active = thread.people.members.filter { !$0.pending && !$0.blocked }
                if active.isEmpty { Text("Sem membros ativos") }
                ForEach(active) { member in
                    NavigationLink(member.name) {
                        PeopleSupportChat(thread: $thread, memberID: member.id)
                    }
                }
            } else {
                NavigationLink("Falar com a administração") { PeopleSupportChat(thread: $thread, memberID: nil) }
            }
        }
        .navigationTitle("Apoio a membros")
    }
}

private struct PeopleSupportChat: View {
    @Binding var thread: DemoThread
    let memberID: String?
    @State private var draft = ""
    private var history: [String] {
        guard let memberID else { return thread.people.support }
        return thread.people.members.first { $0.id == memberID }?.support ?? []
    }

    var body: some View {
        XauXatSettingsList {
            Section("Histórico local") {
                let messages = history
                ForEach(messages.indices, id: \.self) { i in Text(messages[i]) }
                TextField("Mensagem de exemplo", text: $draft)
                Button("Simular envio") {
                    if let memberID {
                        guard thread.people.role.moderates,
                              let index = thread.people.members.firstIndex(where: { $0.id == memberID }) else { return }
                        thread.people.members[index].support.append(draft)
                    } else { thread.people.support.append(draft) }
                    draft = ""
                }
                .disabled(draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .navigationTitle("Apoio")
    }
}
