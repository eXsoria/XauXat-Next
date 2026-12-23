// Group appearance follows XauXat 370, AddGroupView and XauXatHomeView.
// The Next catalogue and the membership actions use the app's local account.
import SwiftUI

private struct GroupRequestRow: Identifiable {
    let offer: GroupResponse.Offer
    let contact: UUID
    let identity: DirectIdentity
    let profileName: String?
    var id: String { offer.id }
}

private func groupFailure(_ error: Error) -> String {
    switch error as? PairedFailure {
    case .network, .blocked: return "A ligação ao Tor está indisponível. Tenta novamente quando estiveres online."
    case .full: return "O grupo está ocupado ou atingiu o limite. Tenta novamente mais tarde."
    case .invalid: return "Verifica o nome do grupo ou o conteúdo da mensagem."
    case .refused: return "O contacto, o convite ou as permissões mudaram. Volta a abrir o grupo."
    case .uncertain: return "Verifica o histórico do grupo antes de tentares novamente."
    default: return "Não foi possível concluir a operação. Volta a abrir o grupo."
    }
}

struct XauGroupsPage: View {
    @ObservedObject var groups: XauGroups
    @ObservedObject var directory: XauConversations
    @ObservedObject var profile: XauProfile
    let palette: XauXatPalette
    let create: () -> Void
    @Environment(\.scenePhase) private var scene
    @State private var requests: [GroupRequestRow] = []
    @State private var issue: String?
    @State private var query = ""
    @State private var prompt: GroupRequestRow?

    private func source(_ row: GroupRequestRow) -> PairedConversation? {
        guard let owner = profile.slotID, owner == groups.owner, scene == .active else { return nil }
        return directory.sessions.first {
            $0.subscriptionID == row.contact && $0.groupContact(for: owner)?.identity == row.identity
        }
    }

    var body: some View {
        let visible = requests.filter { source($0) != nil }
        let rooms = groups.rooms.filter { query.isEmpty || $0.title.localizedCaseInsensitiveContains(query) }
        VStack(spacing: 0) {
            Text("Grupos")
                .accessibilityAddTraits(.isHeader)
                .font(.system(size: 32, weight: .bold)).foregroundStyle(palette.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22).padding(.top, 4).padding(.bottom, 18)
            if groups.failed {
                Button("Não foi possível ler os grupos. Tentar novamente") {
                    Task { await groups.retry() }
                }
                .padding(.horizontal, 22).foregroundStyle(palette.danger)
            }
            if directory.restoring || groups.opening {
                ProgressView().frame(maxHeight: .infinity)
            } else if visible.isEmpty && groups.rooms.isEmpty {
                XauXatEmptyState(palette: palette, title: "Ainda não tens grupos.",
                                 subtitle: "Usa o + para criar um grupo ou aceita o convite de um contacto.",
                                 actionTitle: "Novo grupo ou convite", action: create)
            } else {
                ScrollView {
                    LazyVStack(spacing: 8) {
                        if !groups.rooms.isEmpty {
                            TextField("Pesquisar grupos", text: $query)
                                .padding(.horizontal, 14).frame(height: 40)
                                .background(palette.surface, in: RoundedRectangle(cornerRadius: 12))
                                .padding(.bottom, 8)
                        }
                        ForEach(visible) { row in
                            if let chat = source(row) {
                                Button { prompt = row } label: {
                                    GroupLabel(name: row.offer.name ?? "Convite de grupo",
                                               description: "Convite de \(chat.snapshot?.contactName ?? "contacto")",
                                               palette: palette, invite: true)
                                }
                                .disabled(groups.busy)
                            }
                        }
                        ForEach(rooms) { room in
                            NavigationLink {
                                XauGroupConversation(id: room.id, groups: groups, directory: directory, profile: profile)
                            } label: {
                                GroupLabel(name: room.title, description: room.detail, palette: palette)
                            }
                        }
                        if rooms.isEmpty && !query.isEmpty { Text("Sem resultados").foregroundStyle(palette.muted) }
                        if let issue { Text(verbatim: issue).foregroundStyle(palette.danger).font(.footnote) }
                    }
                    .padding(.horizontal, 22)
                }
            }
        }
        .privacySensitive()
        .confirmationDialog("Convite de grupo", isPresented: Binding(
            get: { prompt != nil && prompt.flatMap { source($0) } != nil },
            set: { if !$0 { prompt = nil } }
        ), titleVisibility: .visible, presenting: prompt) { item in
            if item.offer.available && item.profileName != nil {
                Button(item.offer.approved ? "Retomar adesão" : "Entrar no grupo") { decide(item, join: true) }
            }
            if !item.offer.approved {
                Button("Recusar convite", role: .destructive) { decide(item, join: false) }
            }
            Button("Cancelar", role: .cancel) {}
        } message: { item in
            if let name = item.profileName {
                Text("Ao entrares em \(item.offer.name ?? "este grupo"), os membros vão ver o teu nome «\(name)».")
            } else {
                Text("Para entrares no grupo, define um nome de perfil válido com até 50 caracteres.")
            }
        }
        .onChange(of: scene) { if $0 != .active { prompt = nil; requests = []; issue = nil; query = "" } }
        .task(id: scene) {
            while scene == .active && !Task.isCancelled {
                await readInvites()
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    private func readInvites() async {
        guard let owner = profile.slotID, groups.owner == owner, !directory.restoring else { return }
        var next: [GroupRequestRow] = []
        for chat in directory.sessions {
            guard !Task.isCancelled else { return }
            guard let identity = chat.groupContact(for: owner)?.identity else { continue }
            for invite in await groups.invites(from: chat) {
                next.append(GroupRequestRow(offer: invite, contact: chat.subscriptionID, identity: identity,
                                            profileName: profile.name.flatMap(GroupResponse.cleanName)))
            }
        }
        guard owner == profile.slotID, owner == groups.owner, scene == .active, !Task.isCancelled else { return }
        requests = next
    }

    private func decide(_ row: GroupRequestRow, join: Bool) {
        guard let chat = source(row), let owner = profile.slotID else { return }
        guard !join || row.profileName == profile.name.flatMap(GroupResponse.cleanName) else {
            issue = "O teu nome mudou. Abre o convite novamente."
            return
        }
        issue = nil
        Task {
            do {
                try await groups.decide(row.offer, from: chat, identity: row.identity, join: join,
                                        confirmedName: row.profileName, as: owner)
            }
            catch { if owner == profile.slotID { issue = groupFailure(error) } }
            await readInvites()
        }
    }
}

private struct GroupLabel: View {
    let name: String
    let description: String
    let palette: XauXatPalette
    var invite = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: invite ? "envelope.circle.fill" : "person.2.circle.fill")
                .resizable().scaledToFit().frame(width: 50, height: 50).foregroundStyle(palette.raised)
            VStack(alignment: .leading, spacing: 5) {
                Text(verbatim: name).font(.headline).foregroundStyle(palette.ink).lineLimit(1)
                Text(verbatim: description).font(.subheadline)
                    .foregroundStyle(invite ? palette.selectedTab : palette.muted).lineLimit(2)
            }
            Spacer()
        }.frame(minHeight: 65).contentShape(Rectangle()).accessibilityElement(children: .combine)
    }
}

struct XauCreateGroup: View {
    @ObservedObject var groups: XauGroups
    @ObservedObject var directory: XauConversations
    @ObservedObject var profile: XauProfile
    let finish: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var name = ""
    @State private var room: String?
    @State private var unavailable = false
    @State private var issue: String?
    @FocusState private var focus: Bool

    var body: some View {
        Group {
            if let room {
                XauInviteGroupMember(id: room, groups: groups, directory: directory, profile: profile, finish: finish)
                    .navigationBarBackButtonHidden()
            } else {
                XauXatSettingsList {
                    Button { unavailable = true } label: {
                        Image(systemName: "person.2.circle.fill")
                            .resizable().scaledToFit().frame(height: 128)
                            .foregroundStyle(XauXatPalette(scheme).raised)
                            .overlay(alignment: .bottomTrailing) { Image(systemName: "camera.circle.fill").font(.largeTitle) }
                            .frame(maxWidth: .infinity)
                    }
                    .accessibilityLabel("Imagem do grupo")
                    .listRowBackground(Color.clear)
                    Section {
                        TextField("Nome do grupo", text: $name).focused($focus).accessibilityIdentifier("group.name")
                        Toggle("Incógnito", isOn: Binding(get: { false }, set: { _ in unavailable = true }))
                    } footer: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("O teu nome ficará visível aos membros quando enviares uma mensagem.")
                            Text("Totalmente descentralizado e visível apenas para os membros.")
                            if groups.owner == nil && !directory.restoring { Text("A ligação aos servidores está indisponível nesta versão.") }
                            if let issue { Text(verbatim: issue).foregroundStyle(.red) }
                        }
                    }
                }
                .navigationTitle("Criar grupo")
                .navigationBarTitleDisplayMode(.inline)
                .onAppear { focus = true }
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button(action: finish) { Image(systemName: "xmark") }.accessibilityLabel("Fechar")
                            .disabled(groups.busy)
                    }
                }
                .safeAreaInset(edge: .bottom) {
                    XauXatPrimaryButton(label: "Criar grupo",
                                        enabled: GroupResponse.cleanName(name) != nil && groups.owner != nil
                                            && groups.owner == profile.slotID && !groups.busy && !groups.opening) {
                        guard let owner = profile.slotID else { return }
                        issue = nil
                        Task {
                            do { room = try await groups.create(name, as: owner) }
                            catch { if owner == profile.slotID { issue = groupFailure(error) } }
                        }
                    }
                    .accessibilityIdentifier("group.create")
                    .padding(.horizontal, 22).padding(.vertical, 12).background(.regularMaterial)
                }
            }
        }
        .privacySensitive()
        .interactiveDismissDisabled(groups.busy)
        .xauUnavailable($unavailable)
    }
}

private struct XauInviteGroupMember: View {
    let id: String
    @ObservedObject var groups: XauGroups
    @ObservedObject var directory: XauConversations
    @ObservedObject var profile: XauProfile
    let finish: () -> Void
    @State private var issue: String?
    @State private var query = ""
    @State private var unavailable = false

    var body: some View {
        let owner = profile.slotID
        let contacts = directory.sessions.filter { chat in
            guard let owner, chat.groupContact(for: owner) != nil else { return false }
            return query.isEmpty || chat.snapshot?.contactName.localizedCaseInsensitiveContains(query) == true
        }
        XauXatSettingsList {
            Section {
                Button { unavailable = true } label: { Label("Criar ligação de grupo", systemImage: "link.badge.plus") }
            }
            Section {
                if let owner {
                    ForEach(contacts, id: \.subscriptionID) { chat in
                        if let endpoint = chat.groupContact(for: owner), let snapshot = chat.snapshot {
                            Button {
                                let identity = endpoint.identity
                                Task {
                                    do {
                                        try await groups.invite(chat, identity: identity, to: id, as: owner)
                                        if owner == profile.slotID { finish() }
                                    } catch { if owner == profile.slotID { issue = groupFailure(error) } }
                                }
                            } label: {
                                HStack {
                                    Text(verbatim: snapshot.contactName)
                                    Spacer()
                                    XauContactNumber(number: chat.localNumber)
                                    Image(systemName: "person.badge.plus")
                                }
                            }
                            .disabled(groups.busy || !groups.connected ||
                                      (groups.room(id)?.mayInvite != true && groups.room(id)?.mayRetryInvite != true))
                        }
                    }
                }
                if contacts.isEmpty { Text("Não foram encontrados contactos disponíveis.").foregroundStyle(.secondary) }
            } header: {
                Text(groups.room(id)?.mayRetryInvite == true ? "Seleciona o contacto do convite anterior" : "Convidar membros")
            } footer: {
                if !groups.connected { Button("A ligar ao Tor… Tentar novamente") { Task { await groups.retry() } } }
                if groups.busy { ProgressView() }
                if let issue { Text(verbatim: issue).foregroundStyle(.red) }
            }
        }
        .searchable(text: $query, prompt: "Pesquisar contactos")
        .navigationTitle("Adicionar membros")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) { Button("Concluir", action: finish).disabled(groups.busy) }
        }
        .xauUnavailable($unavailable)
        .privacySensitive()
    }
}

private struct XauGroupConversation: View {
    let id: String
    @ObservedObject var groups: XauGroups
    @ObservedObject var directory: XauConversations
    @ObservedObject var profile: XauProfile
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @State private var draft = ""
    @State private var issue: String?
    @State private var inviting = false
    @State private var unavailable = false
    @State private var submitting = false
    @State private var session: UUID?
    @FocusState private var composing: Bool

    private var room: GroupResponse.Room? { groups.room(id) }
    private var canSend: Bool {
        scene == .active && room?.writable == true && groups.selected == id && !submitting && !groups.busy
            && draft.utf8.count <= 12_000 && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            if let room, groups.owner == profile.slotID {
                if room.phase == .ready && room.mayInvite {
                    Spacer()
                    Label("Convidar membros", systemImage: "person.2.circle.fill").font(.title2.bold())
                    Spacer()
                    XauXatPrimaryButton(label: "Adicionar membros", enabled: !groups.busy) { inviting = true }
                        .padding(.horizontal, 22).padding(.bottom, 12)
                } else {
                    if room.phase != .connected || room.connectingMembers {
                        HStack(spacing: 9) {
                            if room.needsNetwork { ProgressView() }
                            Text(verbatim: room.detail)
                        }
                        .font(.subheadline).padding(10).background(.regularMaterial, in: Capsule())
                        if room.mayRetryInvite {
                            Button("Retomar convite") { inviting = true }
                        }
                    }
                    if groups.failed || (room.needsNetwork && !groups.connected) {
                        Button(groups.failed ? "Voltar a abrir o grupo" : "A ligar ao Tor… Tentar novamente") {
                            Task { await groups.retry() }
                        }.font(.footnote).padding(10).frame(maxWidth: .infinity).background(.regularMaterial)
                    }
                    messages
                    if let issue {
                        Text(verbatim: issue).font(.footnote).foregroundStyle(.red)
                            .frame(maxWidth: .infinity).padding(10).background(.regularMaterial)
                    }
                    if room.writable {
                        XauConversationComposer(draft: $draft, focus: $composing, canSend: canSend,
                                                submit: submit, unavailable: { unavailable = true })
                            .background(.regularMaterial)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ConversationWallpaper(scheme: scheme))
        .navigationBarHidden(false)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack {
                    Text(verbatim: room?.title ?? "Grupo").font(.headline).lineLimit(1)
                    if let room, room.phase == .connected && !room.connectingMembers {
                        Text(verbatim: room.detail).font(.caption)
                    }
                }
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    Button("Adicionar membros") {
                        if room?.mayInvite == true || room?.mayRetryInvite == true { inviting = true }
                        else { unavailable = true }
                    }
                    Button("Informação do grupo") { unavailable = true }
                    Button("Sair do grupo", role: .destructive) { unavailable = true }
                } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel("Opções do grupo")
            }
        }
        .privacySensitive()
        .xauUnavailable($unavailable)
        .sheet(isPresented: $inviting) {
            NavigationView {
                XauInviteGroupMember(id: id, groups: groups, directory: directory, profile: profile) {
                    inviting = false
                }
            }.navigationViewStyle(.stack)
        }
        .task(id: id) {
            let ticket = await groups.select(id)
            if Task.isCancelled { groups.deselect(ticket) } else { session = ticket }
        }
        .onDisappear {
            if let session { groups.deselect(session) }
            session = nil
        }
    }

    private var messages: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 7) {
                    if groups.selected == id {
                        ForEach(groups.history) { row in
                            bubble(row).id(row.id)
                        }
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
            }
            .onChange(of: groups.history.last?.id) { latest in
                if let latest { reader.scrollTo(latest, anchor: .bottom) }
            }
            .onAppear {
                if let last = groups.history.last, groups.selected == id { reader.scrollTo(last.id, anchor: .bottom) }
            }
        }
    }

    private func bubble(_ row: GroupResponse.Row) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if !row.outgoing {
                Text(verbatim: row.name ?? "Membro").font(.subheadline.weight(.semibold))
                    .foregroundStyle(XauXatPalette(scheme).selectedTab).lineLimit(1)
            }
            if row.deleted { Text("Mensagem apagada").italic() }
            else if XauHistory.Message.protectedContent(row.text) { Text("Conteúdo protegido").italic() }
            else { Text(verbatim: row.text).textSelection(.enabled) }
            HStack(spacing: 5) {
                if row.edited { Text("Editada") }
                if let date = row.date { Text(date, style: .time) }
                if let status = row.status { Text(verbatim: status) }
            }.font(.caption2).foregroundStyle(.secondary)
        }
        .modifier(ChatBubbleFace(outgoing: row.outgoing))
        .padding(row.outgoing ? .leading : .trailing, 46)
        .frame(maxWidth: .infinity, alignment: row.outgoing ? .trailing : .leading)
    }

    private func submit() {
        guard canSend, let owner = profile.slotID else { return }
        let value = draft
        submitting = true
        issue = nil
        Task {
            defer { submitting = false }
            do {
                try await groups.post(value, to: id, profile: profile)
                if owner == profile.slotID && draft.utf8.elementsEqual(value.utf8) { draft = "" }
            } catch {
                if owner == profile.slotID { issue = groupFailure(error) }
            }
        }
    }
}
