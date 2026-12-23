// AddGroupMembersView, XauXat 370. See ios/NOTICE.md.
import SwiftUI

@MainActor
struct XauGroupInviteBatch: View {
    typealias Recipient = XauGroups.Recipient
    @ObservedObject var groups: XauGroups
    @ObservedObject var directory: XauConversations
    let account: UUID
    let id: String
    @State private var role: GroupResponse.InviteRole
    @State private var lifetime: XauInviteLifetime
    @State private var custom: Date
    @Environment(\.scenePhase) private var scene
    @State private var selected: [Recipient] = []
    @State private var snapshot: Status?
    @State private var confirm: Prompt?
    @State private var query = ""
    @State private var issue: String?
    @State private var revision = UUID()
    @State private var operation: Task<Void, Never>?

    init(groups: XauGroups, directory: XauConversations, account: UUID, id: String,
         role: GroupResponse.InviteRole, lifetime: XauInviteLifetime, custom: Date) {
        self.groups = groups
        self.directory = directory
        self.account = account
        self.id = id
        _role = State(initialValue: role)
        _lifetime = State(initialValue: lifetime)
        _custom = State(initialValue: custom)
    }

    private struct Status {
        let people: [Recipient]
        let plan: GroupInvitePlan
    }

    private enum Prompt: Identifiable {
        case invite([Recipient], GroupInvitation.Selection)
        case cancel(String, Recipient?)

        var id: String {
            switch self {
            case .invite: return "invite"
            case .cancel: return "cancel"
            }
        }
    }

    private var room: GroupResponse.Room? {
        guard scene == .active, groups.owner == account, directory.groups === groups,
              let room = groups.room(id), !room.departing else { return nil }
        return room
    }

    var body: some View {
        Group {
            if let room {
                XauXatSettingsList {
                    if let snapshot {
                        let queued = room.hasBatch || snapshot.plan.queuedCount > 0
                        if queued { progress(snapshot) }
                        else if room.mayInvite { options }
                        recipients(snapshot, queued: queued)
                        if !queued && room.mayInvite {
                            Section {
                                Button("Convidar (\(selected.count))") { propose(snapshot) }
                                    .disabled(selected.isEmpty || selected.count > snapshot.plan.remaining || groups.busy)
                                    .accessibilityIdentifier("group.invite.batch.confirm")
                            } footer: {
                                Text("Os convites seguem um de cada vez com a aplicação aberta. Cada pessoa tem até 24 horas depois do envio para aceitar, sem ultrapassar o prazo escolhido.")
                            }
                        }
                    } else if issue == nil { ProgressView() }
                    if let issue {
                        Section {
                            Text(verbatim: issue).foregroundStyle(.red)
                            Button("Atualizar") { refresh() }
                        }
                    }
                }
                .disabled(operation != nil)
                .overlay { if operation != nil { ProgressView() } }
                .searchable(text: $query, prompt: "Pesquisar contactos")
                .task(id: revision) { await observe() }
                .alert(item: $confirm, content: prompt)
            } else { Color.clear }
        }
        .navigationTitle("Adicionar membros")
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: room == nil) { if $0 { close() } }
        .onDisappear { close() }
        .privacySensitive()
    }

    private var options: some View {
        Section {
            Picker("Papel", selection: $role) {
                ForEach(GroupResponse.InviteRole.allCases) { role in
                    Text(verbatim: role.title).tag(role)
                }
            }
            Picker("Prazo geral", selection: $lifetime) {
                ForEach(XauInviteLifetime.allCases, id: \.self) { value in
                    Text(verbatim: value == .never ? "Sem limite geral" : value.title).tag(value)
                }
            }
            if lifetime == .custom {
                DatePicker("Até", selection: $custom, in: Date()...)
            }
        } footer: {
            if role == .owner { Text("Todas as pessoas selecionadas terão acesso de proprietário.") }
            else if role == .observer { Text("Os observadores podem ler o grupo sem publicar mensagens.") }
        }
    }

    private func progress(_ status: Status) -> some View {
        Section {
            Text("Em espera por envio · \(status.plan.queuedCount)")
            if let batch = status.plan.batch, status.plan.queuedCount > 0 {
                Button("Cancelar convites em espera", role: .destructive) { confirm = .cancel(batch, nil) }
            }
            if !groups.connected { Button("Voltar a ligar ao Tor") { Task { await groups.retry() } } }
        } footer: {
            Text("Os convites já enviados podem ser revogados na lista de membros. Para retomar os restantes, mantém as conversas disponíveis e a aplicação aberta.")
        }
    }

    private func recipients(_ status: Status, queued: Bool) -> some View {
        let visible = groups.recipients(for: account)
        return Section {
            ForEach(status.people) { person in
                if visible.contains(person), query.isEmpty || person.name.localizedCaseInsensitiveContains(query),
                   let index = status.people.firstIndex(of: person) {
                    let state = status.plan.states[index]
                    let checked = selected.contains(person)
                    Button {
                        if state.cancellable, let batch = status.plan.batch {
                            confirm = .cancel(batch, person)
                        } else if checked {
                            selected.removeAll { $0 == person }
                        } else if !queued, state == .eligible, selected.count < status.plan.remaining {
                            selected.append(person)
                        }
                    } label: {
                        HStack {
                            Text(verbatim: person.name)
                            XauContactNumber(number: person.number)
                            Spacer()
                            if !queued && state == .eligible {
                                Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                            } else {
                                Text(verbatim: state.label).font(.footnote).foregroundStyle(.secondary)
                                if state.cancellable { Image(systemName: "xmark.circle").foregroundColor(.red) }
                            }
                        }
                    }
                    .accessibilityAddTraits(checked ? .isSelected : [])
                    .disabled(groups.busy || (!state.cancellable && (queued || state != .eligible ||
                              (!checked && selected.count >= status.plan.remaining))))
                }
            }
            if visible.isEmpty { Text("Não foram encontrados contactos disponíveis.").foregroundStyle(.secondary) }
        } header: {
            Text(queued ? "Estado dos convites" : "Contactos · \(status.plan.remaining) vagas")
        } footer: {
            if status.plan.occupied >= status.plan.memberLimit {
                Text("O plano atual permite até \(status.plan.memberLimit) membros. Os membros atuais permanecem no grupo.")
                if status.plan.queuedCount > 0 {
                    Text("Os convites em espera só avançam quando houver vagas.")
                }
            } else {
                Text("Lugares ocupados, incluindo convites enviados · \(status.plan.occupied) de \(status.plan.memberLimit)")
            }
        }
    }

    private func propose(_ status: Status) {
        guard !selected.isEmpty, selected.count <= status.plan.remaining, room?.mayInvite == true,
              let offer = groups.selectInvite(to: id, role: role, expiresAt: lifetime.deadline(custom: custom),
                                              pending: nil, account: account) else {
            issue = "Verifica o prazo, o grupo e os contactos selecionados."
            return
        }
        confirm = .invite(selected, offer)
    }

    private func prompt(_ action: Prompt) -> Alert {
        let cancel = Alert.Button.cancel(Text("Voltar"))
        switch action {
        case let .invite(people, invitation):
            let names = people.map { "\($0.name) (#\($0.number))" }.joined(separator: ", ")
            let deadline = invitation.expiresAt == nil ? "Sem prazo geral" : GroupInvitation.detail(invitation.expiresAt)
            let message = "\(invitation.title) · \(invitation.role.title)\n\(names)\n\n\(deadline). Cada convite é válido até 24 horas após o envio."
            return Alert(title: Text("Convidar estas pessoas?"), message: Text(verbatim: message),
                         primaryButton: .default(Text("Convidar")) { apply(action) }, secondaryButton: cancel)
        case let .cancel(_, person):
            let title = person.map { "Cancelar o convite de \($0.name) (#\($0.number))?" } ?? "Cancelar todos os convites em espera?"
            return Alert(title: Text(verbatim: title), message: Text("Os convites já enviados mantêm-se."),
                         primaryButton: .destructive(Text("Cancelar convites")) { apply(action) }, secondaryButton: cancel)
        }
    }

    private func apply(_ action: Prompt) {
        guard operation == nil, room != nil else { return }
        operation = Task { @MainActor in
            defer { operation = nil }
            do {
                switch action {
                case let .invite(people, invitation):
                    try await groups.inviteMany(people, selection: invitation)
                case let .cancel(batch, person):
                    try await groups.cancelBatch(id, batch: batch, person: person, account: account)
                }
                if !Task.isCancelled { selected = []; refresh() }
            } catch {
                if !Task.isCancelled { issue = "O grupo ou a seleção mudou. Atualiza a lista antes de continuar." }
            }
        }
    }

    private func observe() async {
        while !Task.isCancelled, room != nil {
            let people = groups.recipients(for: account)
            do {
                let plan = try await groups.invitePlan(id, for: people, account: account)
                guard !Task.isCancelled, room != nil else { return }
                snapshot = Status(people: people, plan: plan)
                let eligible = zip(people, plan.states).filter { $0.1 == .eligible }.map { $0.0 }
                selected.removeAll { !eligible.contains($0) }
                if selected.count > plan.remaining {
                    // A change of plan must never send a silent subset.
                    selected = []
                    confirm = nil
                }
            } catch {
                if !Task.isCancelled { issue = "Não foi possível consultar os convites." }
                return
            }
            do { try await Task.sleep(nanoseconds: 4_000_000_000) } catch { return }
        }
    }

    private func refresh() {
        issue = nil
        snapshot = nil
        revision = UUID()
    }

    private func close() {
        operation?.cancel()
        selected = []
        confirm = nil
        query = ""
        snapshot = nil
    }
}
