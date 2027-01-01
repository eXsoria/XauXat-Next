// Group appearance follows XauXat 370, AddGroupView and XauXatHomeView.
// The Next catalogue and the membership actions use the app's local account.
// Interface de eXsoria/XauXat 8d263036, XauXatHomeView.swift (AGPL-3.0-only).
import SwiftUI

private struct GroupRequestRow: Identifiable {
    let offer: GroupResponse.Offer
    let contact: UUID
    let identity: DirectIdentity
    let profileName: String?
    var id: String { offer.id }

    func description(from contact: String) -> String {
        if offer.hasExpired() { return "Convite expirado de \(contact)" }
        let sender = "Convite de \(contact)"
        return offer.expiresAt == nil ? sender : sender + " · " + GroupInvitation.detail(offer.expiresAt)
    }

    var validity: String {
        offer.expiresAt == nil ? "" : " \(GroupInvitation.detail(offer.expiresAt))."
    }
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
    @State private var searching = false
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @State private var prompt: GroupRequestRow?
    @State private var challenge: XauGroupChallenge?
    @State private var pendingRoute: GroupPrivacy.Route?
    @State private var route: GroupPrivacy.Route?
    @State private var archive: GroupPrivacy.Grant?

    private var relayNotice: XauXatRelayNotice.Level? {
        guard archive == nil, scene == .active, groups.owner == profile.slotID,
              !groups.rooms.isEmpty, !groups.connected, !groups.failed else { return nil }
        return .connecting
    }

    private var showSearch: Bool {
        searching || !query.isEmpty || voiceOver || archive != nil
    }

    private func source(_ row: GroupRequestRow) -> PairedConversation? {
        guard let owner = profile.slotID, owner == groups.owner, scene == .active else { return nil }
        return directory.sessions.first {
            $0.subscriptionID == row.contact && $0.groupContact(for: owner)?.identity == row.identity
        }
    }

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let visible = archive == nil ? requests.filter {
            source($0) != nil && (term.isEmpty || ($0.offer.name ?? "Convite de grupo").localizedCaseInsensitiveContains(term))
        } : []
        let visibleAccount = scene == .active && groups.owner != nil && groups.owner == profile.slotID
        let available = visibleAccount ? (archive.map { groups.protectedRooms($0) } ?? groups.rooms) : []
        let rooms = available
            .filter { term.isEmpty || $0.title.localizedCaseInsensitiveContains(term) }
            .sorted { ($0.lastDate ?? .distantPast) > ($1.lastDate ?? .distantPast) }
        VStack(spacing: 0) {
            XauXatListTitle(title: "Grupos", palette: palette,
                            searchRevealed: showSearch, relayNotice: relayNotice)
            if groups.failed {
                Button("Não foi possível ler os grupos. Tentar novamente") {
                    Task { await groups.retry() }
                }
                .padding(.horizontal, 22).foregroundStyle(palette.danger)
            }
            if showSearch {
                search
                    .padding(.horizontal, 22)
                    .padding(.bottom, 12)
                    .transition(
                        .asymmetric(
                            insertion: .move(edge: .top).combined(with: .opacity),
                            removal: .move(edge: .top).combined(with: .opacity)
                        )
                    )
            }
            if directory.restoring || groups.opening {
                ProgressView().frame(maxHeight: .infinity)
            } else if archive == nil && visible.isEmpty && available.isEmpty && query.isEmpty {
                XauXatEmptyState(palette: palette, title: "Ainda não tens grupos.",
                                 subtitle: "Usa o + para criar um grupo ou aceita o convite de um contacto.",
                                 actionTitle: "Novo grupo ou convite", action: create)
                    .contentShape(Rectangle())
                    .modifier(XauSearchPull(searching: $searching, query: query))
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(visible) { row in
                            if let chat = source(row) {
                                Button { prompt = row } label: {
                                    GroupLabel(name: row.offer.name ?? "Convite de grupo",
                                               description: row.description(from: chat.snapshot?.contactName ?? "contacto"),
                                               palette: palette, invite: true)
                                }
                                .disabled(groups.busy)
                            }
                        }
                        ForEach(rooms) { room in groupRow(room, viewing: archive) }
                        if archive != nil && rooms.isEmpty {
                            Text("Não há grupos arquivados.")
                                .foregroundStyle(palette.muted)
                                .padding(.top, 30)
                        } else if visible.isEmpty && rooms.isEmpty && !query.isEmpty {
                            VStack(spacing: 8) {
                                Text("Sem resultados")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(palette.ink)

                                Text("Não há grupos que correspondam à pesquisa.")
                                    .font(.system(size: 14, weight: .regular))
                                    .foregroundStyle(palette.muted)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.top, 30)
                        }
                        if let issue { Text(verbatim: issue).foregroundStyle(palette.danger).font(.footnote) }
                    }
                    .padding(.horizontal, 22)
                }
                .modifier(XauSearchPull(searching: $searching, query: query, enabled: archive == nil))
                .refreshable {
                    guard scene == .active, archive == nil, groups.owner == profile.slotID,
                          directory.calls.current == nil, !directory.restoring else { return }
                    await groups.retry()
                }
            }
        }
        .animation(.easeOut(duration: 0.20), value: relayNotice)
        .privacySensitive()
        .background {
            NavigationLink(isActive: Binding(
                get: { route.map { groups.authorized($0) && profile.slotID == $0.owner } == true },
                set: { active in
                    guard !active else { return }
                    let protected = route?.protected == true
                    route = nil
                    if protected { groups.endProtectedAccess() }
                }
            )) {
                if let route, groups.authorized(route), profile.slotID == route.owner {
                    XauGroupConversation(route: route, groups: groups, directory: directory, profile: profile)
                        .id(route.id)
                }
            } label: { EmptyView() }
        }
        .sheet(item: $challenge, onDismiss: openAfterChallenge) { XauGroupChallengeView(gate: $0) }
        .confirmationDialog("Convite de grupo", isPresented: Binding(
            get: { prompt != nil && prompt.flatMap { source($0) } != nil },
            set: { if !$0 { prompt = nil } }
        ), titleVisibility: .visible, presenting: prompt) { item in
            if item.offer.mayJoin && item.profileName != nil {
                if item.offer.classic == true {
                    Button(item.offer.approved ? "Retomar com cifragem clássica" : "Entrar com cifragem clássica") {
                        decide(item, join: true, acceptingClassic: true)
                    }
                    .accessibilityIdentifier("group.join.classic")
                } else {
                    Button(item.offer.approved ? "Retomar adesão" : "Entrar no grupo") { decide(item, join: true) }
                }
            }
            if item.offer.mayDecline {
                Button(item.offer.hasExpired() ? "Descartar convite" : "Recusar convite", role: .destructive) {
                    decide(item, join: false)
                }
            }
            Button("Cancelar", role: .cancel) {}
        } message: { item in
            if item.offer.hasExpired() {
                Text("Este convite expirou. Pede um novo convite para entrar no grupo.")
            } else if !item.offer.available {
                Text("Este convite ainda não é compatível com esta versão.")
            } else if let name = item.profileName {
                if item.offer.classic == true {
                    Text("Este grupo usa a cifragem clássica da versão 0.0.1, sem proteção pós-quântica. A conversa privada mantém a sua proteção. Os membros de «\(item.offer.name ?? "este grupo")» vão ver o teu nome «\(name)». \(item.offer.role == "observer" ? "Podes ler as mensagens e abrir ficheiros recebidos." : "Podes trocar mensagens de texto e abrir ficheiros recebidos.")\(item.validity)")
                } else if item.offer.role == "observer" {
                    Text("Vais entrar em \(item.offer.name ?? "este grupo") como observador. Podes ler as mensagens. Os membros vão ver o teu nome «\(name)».\(item.validity)")
                } else {
                    Text("Ao entrares em \(item.offer.name ?? "este grupo"), os membros vão ver o teu nome «\(name)».\(item.validity)")
                }
            } else {
                Text("Para entrares no grupo, define um nome de perfil válido com até 50 caracteres.")
            }
        }
        .onChange(of: scene) { if $0 != .active { reset() } }
        .onChange(of: profile.slotID) { _ in reset() }
        .onChange(of: groups.owner) { _ in reset() }
        .onChange(of: groups.privacy?.session) { _ in
            closeArchive()
            challenge = nil
            pendingRoute = nil
        }
        .onChange(of: route.map(groups.authorized)) { if $0 == false { route = nil } }
        .onChange(of: groups.privacy?.archive?.revision) { _ in closeArchive() }
        .onDisappear { closeArchive() }
        .task(id: scene) {
            while scene == .active && !Task.isCancelled {
                await readInvites()
                try? await Task.sleep(nanoseconds: 3_000_000_000)
            }
        }
    }

    @ViewBuilder private var search: some View {
        if archive != nil {
            HStack {
                Label("Grupos arquivados", systemImage: "archivebox").font(.headline)
                Spacer()
                Button("Fechar") {
                    closeArchive()
                    groups.endProtectedAccess()
                }
                .accessibilityIdentifier("xauxat.archive.close")
            }
            .foregroundStyle(palette.ink)
        } else {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(palette.muted)

                TextField("Pesquisar grupos", text: $query)
                    .font(.system(size: 15, weight: .regular))
                    .foregroundStyle(palette.ink)
                    .tint(palette.ink)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .submitLabel(.search)
                    .privacySensitive()
                    .accessibilityIdentifier("xauxat.search.groups")
                if groups.owner == profile.slotID, groups.privacy?.archiveStamp != nil {
                    Button {
                        guard scene == .active, groups.owner == profile.slotID, challenge == nil else { return }
                        closeArchive()
                        challenge = XauGroupChallenge(.browse, groups: groups, profile: profile, finish: received)
                    } label: {
                        Image(systemName: "archivebox")
                            .frame(width: 40, height: 40)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Grupos arquivados")
                    .accessibilityHint("Abre o formulário seguro para confirmar o PIN.")
                    .accessibilityIdentifier("xauxat.search.archive")
                }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(palette.muted)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Limpar pesquisa")
                }
            }
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func closeArchive() {
        query = ""
        archive = nil
    }

    private func reset() {
        searching = false
        closeArchive()
        prompt = nil
        challenge = nil
        requests = []
        issue = nil
        pendingRoute = nil
        if route?.protected == true || route?.owner != profile.slotID { route = nil }
    }

    private func received(_ result: XauGroupChallenge.Outcome) {
        guard scene == .active, groups.owner == profile.slotID else { return }
        switch result {
        case .route(let next): pendingRoute = next
        case .archive(let access):
            guard groups.privacy?.matches(access) == true else { return }
            query = ""
            archive = access
            prompt = nil
            issue = nil
        case .changed: closeArchive()
        }
    }

    private func openAfterChallenge() {
        defer { pendingRoute = nil }
        guard let pendingRoute, scene == .active, pendingRoute.owner == profile.slotID,
              groups.authorized(pendingRoute) else { return }
        route = pendingRoute
    }

    private func groupRow(_ room: GroupListing, viewing grant: GroupPrivacy.Grant?) -> some View {
        XauGroupRowActions<GroupLabel>(palette: palette, locked: room.locked, archived: grant != nil, action: { action in
            guard scene == .active, groups.owner == profile.slotID, let state = groups.privacy,
                  grant == archive, grant.map(state.matches) ?? true,
                  state.hidden.contains(room.id) == (grant != nil), !groups.busy,
                  challenge == nil, route == nil else { return }
            let purpose: XauGroupChallenge.Purpose
            switch action {
            case .open:
                if let direct = state.unlockedRoute(room.id, grant: grant) { route = direct; return }
                purpose = .open(room.id, grant)
            case .lock: purpose = .lock(room.id)
            case .archive: purpose = .archive(room.id, hidden: grant == nil)
            }
            challenge = XauGroupChallenge(purpose, groups: groups, profile: profile, finish: received)
        }, content: {
            GroupLabel(name: room.title, description: MessageFormatting.preview(room.preview, truncated: true), palette: palette,
                       time: room.lastDate, unread: room.unread, locked: room.locked)
        })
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
        if let prompt, !next.contains(where: {
            $0.contact == prompt.contact && $0.identity == prompt.identity && $0.offer == prompt.offer
        }) { self.prompt = nil }
    }

    private func decide(_ row: GroupRequestRow, join: Bool, acceptingClassic: Bool = false) {
        guard let chat = source(row), let owner = profile.slotID,
              requests.contains(where: {
                  $0.contact == row.contact && $0.identity == row.identity && $0.offer == row.offer
              }) else { return }
        guard join ? row.offer.mayJoin : row.offer.mayDecline else {
            issue = row.offer.hasExpired() ? "Este convite expirou." : "O convite mudou. Abre-o novamente."
            return
        }
        guard !join || row.profileName == profile.name.flatMap(GroupResponse.cleanName) else {
            issue = "O teu nome mudou. Abre o convite novamente."
            return
        }
        issue = nil
        Task {
            do {
                try await groups.decide(row.offer, from: chat, identity: row.identity, join: join,
                                        acceptingClassic: acceptingClassic, confirmedName: row.profileName, as: owner)
            }
            catch { if owner == profile.slotID { issue = groupFailure(error) } }
            await readInvites()
        }
    }
}

private struct GroupLabel: View {
    @Environment(\.xauRowRevealed) private var revealed
    let name: String
    let description: String
    let palette: XauXatPalette
    var invite = false
    var time: Date?
    var unread = 0
    var locked = false

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: invite ? "envelope.circle.fill" : "person.2.circle.fill")
                .resizable().scaledToFit().frame(width: 50, height: 50).foregroundStyle(palette.raised)
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: name)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(palette.ink)
                        .lineLimit(1)

                    Spacer(minLength: 10)

                    if !revealed, !locked, let time {
                        xauListTimestamp(time)
                            .font(.system(size: 11, weight: .regular))
                            .foregroundStyle(palette.faint)
                    }
                }

                HStack(spacing: 7) {
                    if locked {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(palette.faint)
                    }

                    Text(verbatim: description)
                        .font(.system(size: 13.5, weight: .regular))
                        .foregroundStyle(palette.muted)
                        .lineLimit(1)
                        .privacySensitive()

                    Spacer(minLength: 8)

                    if unread > 0 && !locked {
                        XauUnreadBadge(unread: unread, palette: palette)
                    }
                }
            }
            .offset(y: 1)
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(palette.line.opacity(0.40))
                .frame(height: 0.5)
                .padding(.leading, 64)
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(invite ? "Abre este convite" : "Abre esta conversa")
    }
}

struct XauCreateGroup: View {
    @ObservedObject var groups: XauGroups
    @ObservedObject var directory: XauConversations
    @ObservedObject var profile: XauProfile
    let finish: () -> Void
    @Environment(\.colorScheme) private var scheme
    @State private var name = ""
    @State private var classic = false
    @State private var room: String?
    @State private var unavailable = false
    @State private var issue: String?
    @FocusState private var focus: Bool

    // XauXat 8d263036 · NewChat/AddGroupView.swift (AGPL-3.0).
    private var ownerName: String? { profile.name.flatMap(GroupResponse.cleanName) }
    private var canCreate: Bool {
        ownerName != nil && GroupResponse.cleanName(name) != nil && groups.owner != nil
            && groups.owner == profile.slotID && !groups.busy && !groups.opening
    }

    private func createGroup() {
        guard canCreate else { return }
        guard let owner = profile.slotID, let ownerName else { return }
        let title = name
        let compatible = classic
        issue = nil
        Task {
            guard owner == profile.slotID, compatible == classic, title == name,
                  ownerName == profile.name.flatMap(GroupResponse.cleanName) else { return }
            do { room = try await groups.create(title, ownerName: ownerName, as: owner, classic: compatible) }
            catch { if owner == profile.slotID { issue = groupFailure(error) } }
        }
    }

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
                    .buttonStyle(.borderless)
                    .padding(.horizontal, 10)
                    .accessibilityLabel("Imagem do grupo")
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 8, leading: 0, bottom: 0, trailing: 0))
                    Section {
                        ZStack(alignment: .leading) {
                            if !name.isEmpty && GroupResponse.cleanName(name) == nil {
                                Button { issue = "Escolhe um nome válido com até 50 caracteres." } label: {
                                    Image(systemName: "exclamationmark.circle").foregroundColor(.red)
                                }
                                .accessibilityLabel("Nome inválido")
                                .buttonStyle(.borderless)
                            } else {
                                Image(systemName: "pencil").foregroundColor(.secondary)
                            }
                            TextField("Nome do grupo", text: $name)
                                .padding(.leading, 36)
                                .focused($focus)
                                .submitLabel(.continue)
                                .onSubmit { createGroup() }
                                .onChange(of: name) { _ in issue = nil }
                                .accessibilityIdentifier("group.name")
                        }
                        Toggle("Incógnito", isOn: Binding(get: { false }, set: { _ in unavailable = true }))
                    } footer: {
                        VStack(alignment: .leading, spacing: 4) {
                            if let ownerName {
                                Text("Os membros vão ver o teu nome «\(ownerName)».")
                            } else {
                                Text("Define um nome de perfil válido com até 50 caracteres para criares o grupo.")
                            }
                            Text("Totalmente descentralizado e visível apenas para os membros.")
                            if groups.owner == nil && !directory.restoring { Text("A ligação aos servidores está indisponível nesta versão.") }
                            if let issue { Text(verbatim: issue).foregroundStyle(.red) }
                        }
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .onTapGesture { focus = false }
                    }
                    Section {
                        Toggle("Compatível com a 0.0.1", isOn: $classic)
                            .accessibilityIdentifier("group.create.classic")
                            .disabled(groups.busy)
                    } footer: {
                        if classic {
                            Text("Este grupo usa cifragem clássica, sem proteção pós-quântica. Os convites são individuais e o envio está limitado a texto. As conversas privadas mantêm a sua proteção.")
                        } else {
                            Text("Por defeito, só os contactos da 2.0 podem entrar neste grupo. A escolha é definitiva.")
                        }
                    }
                }
                .navigationTitle("Criar grupo")
                .navigationBarTitleDisplayMode(.inline)
                .task {
                    do { try await Task.sleep(nanoseconds: 1_000_000_000) } catch { return }
                    if !Task.isCancelled, room == nil, name.isEmpty { focus = true }
                }
                .toolbar {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button(action: finish) { Image(systemName: "xmark") }.accessibilityLabel("Fechar")
                            .disabled(groups.busy)
                    }
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    XauXatPrimaryButton(label: "Criar grupo", enabled: canCreate, action: createGroup)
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

// AddGroupMembersView.swift, eXsoria/XauXat 8d263036. AGPL-3.0-only.
struct XauInviteGroupMember: View {
    @FocusState private var searchFocussed: Bool
    @Environment(\.colorScheme) private var scheme
    private struct Choice {
        let subscription: UUID
        let identity: DirectIdentity
        let invitation: GroupInvitation.Selection
        var account: UUID { invitation.account }
        var retry: Bool { invitation.pending != nil }
    }

    let id: String
    @ObservedObject var groups: XauGroups
    @ObservedObject var directory: XauConversations
    @ObservedObject var profile: XauProfile
    @ObservedObject private var plus = XauXatPlusEntitlements.shared
    let finish: () -> Void
    @State private var issue: String?
    @State private var query = ""
    @State private var unavailable = false
    @State private var role: GroupResponse.InviteRole = .member
    @State private var lifetime = XauInviteLifetime.never
    @State private var custom = Date().addingTimeInterval(86_400)
    @State private var originalOffer: GroupResponse.Member?
    @State private var confirmation: Choice?
    @Environment(\.scenePhase) private var scene

    private var atCapacity: Bool {
        guard let occupied = groups.room(id)?.memberCount else { return true }
        return occupied >= plus.access.groupMemberLimit
    }

    private func contact(for choice: Choice) -> PairedConversation? {
        guard scene == .active, profile.slotID == choice.account, groups.owner == choice.account else { return nil }
        return directory.sessions.first {
            $0.subscriptionID == choice.subscription && $0.groupContact(for: choice.account)?.identity == choice.identity
        }
    }

    private func confirm(_ choice: Choice) {
        guard choice.retry || !atCapacity else {
            issue = "O grupo atingiu o limite de \(plus.access.groupMemberLimit) membros do plano atual."
            return
        }
        guard GroupInvitation.valid(choice.invitation.expiresAt) else {
            issue = "O prazo do convite terminou. Escolhe outra data."
            return
        }
        issue = nil
        Task {
            guard let chat = contact(for: choice) else { return }
            do {
                try await groups.invite(chat, identity: choice.identity, choice: choice.invitation)
                if choice.account == profile.slotID { finish() }
            } catch {
                if choice.account == profile.slotID { issue = groupFailure(error) }
            }
        }
    }

    var body: some View {
        let owner = profile.slotID
        let classic = groups.room(id)?.textOnly == true
        let currentOffer = groups.pendingMember(in: id)
        let member = originalOffer ?? currentOffer
        let expiredOrReplaced = originalOffer != nil && originalOffer != currentOffer
        let pending = member.flatMap { GroupResponse.InviteRole(rawValue: $0.role) }
        let choice = pending ?? role
        let term = query.trimmingCharacters(in: .whitespaces)
        let contacts = directory.sessions.filter { chat in
            guard let owner, chat.groupContact(for: owner) != nil else { return false }
            return term.isEmpty || chat.snapshot?.contactName.localizedCaseInsensitiveContains(term) == true
        }
        XauXatSettingsList {
            if scene == .active, owner == groups.owner, let room = groups.room(id) {
                HStack(spacing: 10) {
                    Image(systemName: "person.2.circle.fill")
                        .resizable().scaledToFit()
                        .frame(width: 48, height: 48)
                        .foregroundStyle(XauXatPalette(scheme).raised)
                    Text(verbatim: room.title)
                        .font(.headline).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .center)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            Section {
                Button { unavailable = true } label: { Label("Criar ligação de grupo", systemImage: "link.badge.plus") }
                if !classic, let owner, let room = groups.room(id), room.hasBatch || room.mayInvite {
                    NavigationLink {
                        XauGroupInviteBatch(groups: groups, directory: directory, account: owner, id: id,
                                            role: role, lifetime: lifetime, custom: custom)
                    } label: {
                        Label(room.hasBatch ? "Convites em espera" : "Selecionar vários contactos",
                              systemImage: "person.2.badge.plus")
                    }
                    .accessibilityIdentifier("group.invite.batch")
                }
            } footer: {
                if classic {
                    Text("Grupo compatível com a 0.0.1. Envia um convite de cada vez, sem prazo, com cifragem clássica.")
                }
            }
            Section {
                if let pending {
                    HStack { Text("Papel"); Spacer(); Text(verbatim: pending.title).foregroundStyle(.secondary) }
                } else {
                    Picker("Função do novo membro", selection: $role) {
                        ForEach(GroupResponse.InviteRole.allCases.filter { !classic || $0 == .member || $0 == .observer }) { role in
                            Text(verbatim: role.title).tag(role)
                        }
                    }
                    .frame(height: 36)
                    .disabled(groups.busy)
                }
            } footer: {
                if pending != nil { Text("Retoma o convite com o mesmo contacto e papel.") }
                else if role == .observer { Text("Um observador pode ler as mensagens do grupo, mas não pode escrever.") }
                else if role == .owner { Text("A pessoa será também proprietária do grupo.") }
            }
            if !classic { expiry(member) }
            Section {
                xauMemberSearchField(text: $query, focussed: $searchFocussed, XauXatPalette(scheme).ink, .secondary)
                    .padding(.leading, 2)
                    .accessibilityIdentifier("group.invite.search")
                if let owner {
                    ForEach(contacts, id: \.subscriptionID) { chat in
                        if let endpoint = chat.groupContact(for: owner), let snapshot = chat.snapshot {
                            Button {
                                let deadline = classic ? nil : (member == nil ? lifetime.deadline(custom: custom) : member?.inviteExpiresAt)
                                guard GroupInvitation.valid(deadline) else {
                                    issue = "Escolhe uma data futura para o convite."
                                    return
                                }
                                guard let invitation = groups.selectInvite(to: id, role: choice, expiresAt: deadline,
                                                                           pending: member, account: owner) else {
                                    issue = "O grupo ou o convite mudou. Volta a abrir a lista de membros."
                                    return
                                }
                                issue = nil
                                confirmation = Choice(subscription: chat.subscriptionID, identity: endpoint.identity,
                                                      invitation: invitation)
                            } label: {
                                recipient(chat, snapshot, contacts)
                            }
                            .disabled(groups.busy || !groups.connected || expiredOrReplaced ||
                                      (pending == nil && (groups.room(id)?.mayInvite != true || atCapacity)))
                        }
                    }
                }
                if contacts.isEmpty {
                    Text("Não foram encontrados contactos disponíveis.")
                        .foregroundColor(.secondary)
                        .padding()
                        .frame(maxWidth: .infinity, alignment: .center)
                        .listRowBackground(Color.clear)
                }
            } header: {
                Text(pending != nil ? "Seleciona o contacto do convite anterior" : "Convidar membros")
            } footer: {
                if pending == nil, let occupied = groups.room(id)?.memberCount {
                    if atCapacity {
                        Text("O plano atual permite até \(plus.access.groupMemberLimit) membros. Os membros atuais permanecem no grupo.")
                    } else {
                        Text("Lugares ocupados, incluindo convites enviados · \(occupied) de \(plus.access.groupMemberLimit)")
                    }
                }
                if expiredOrReplaced { Text("O convite mudou ou expirou. Fecha esta lista e volta a abrir para criar outro.") }
                if !groups.connected { Button("A ligar ao Tor… Tentar novamente") { Task { await groups.retry() } } }
                if groups.busy { ProgressView() }
                if let issue { Text(verbatim: issue).foregroundStyle(.red) }
            }
        }
        .confirmationDialog("Convite de grupo", isPresented: Binding(
            get: { confirmation.flatMap(contact(for:)) != nil },
            set: { if !$0 { confirmation = nil } }
        ), titleVisibility: .visible, presenting: confirmation) { item in
            Button(item.retry ? "Retomar convite" : "Enviar convite") { confirm(item) }
            Button("Cancelar", role: .cancel) {}
        } message: { item in
            if let chat = contact(for: item), let name = chat.snapshot?.contactName {
                if item.invitation.classic {
                    Text("Convidar \(name) (#\(chat.localNumber)) para \(item.invitation.title) como \(item.invitation.role.title.lowercased())? Este grupo usa a cifragem clássica da 0.0.1, sem proteção pós-quântica.")
                } else {
                    Text("Convidar \(name) (#\(chat.localNumber)) para \(item.invitation.title) com o papel de \(item.invitation.role.title.lowercased())? \(GroupInvitation.detail(item.invitation.expiresAt)).")
                }
            }
        }
        .onChange(of: scene) { if $0 != .active { confirmation = nil } }
        .onAppear { if originalOffer == nil { originalOffer = currentOffer } }
        .onChange(of: currentOffer) { offer in
            if originalOffer == nil { originalOffer = offer }
            if confirmation?.invitation.pending != offer { confirmation = nil }
        }
        .navigationTitle("Adicionar membros")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) { Button("Concluir", action: finish).disabled(groups.busy) }
        }
        .xauUnavailable($unavailable)
        .privacySensitive()
    }

    private func recipient(_ chat: PairedConversation, _ snapshot: PairedSnapshot,
                           _ contacts: [PairedConversation]) -> some View {
        HStack {
            XauXatAvatar(placement: .title, image: snapshot.photo?.thumbnail)
                .scaleEffect(30.0 / 32.0)
                .frame(width: 30, height: 30)
                .padding(.trailing, 2)
            Text(verbatim: snapshot.contactName)
                .foregroundColor(XauXatPalette(scheme).ink)
                .lineLimit(1)
            Spacer()
            if contacts.contains(where: { $0 !== chat && $0.snapshot?.contactName == snapshot.contactName }) {
                XauContactNumber(number: chat.localNumber)
            }
            Image(systemName: confirmation?.subscription == chat.subscriptionID
                ? "checkmark.circle.fill" : "circle")
                .foregroundColor(confirmation?.subscription == chat.subscriptionID
                    ? Color.accentColor : Color(uiColor: .tertiaryLabel))
        }
    }

    private func expiry(_ pending: GroupResponse.Member?) -> some View {
        Section {
            if let pending {
                Text(verbatim: GroupInvitation.detail(pending.inviteExpiresAt))
            } else {
                Picker("Expira", selection: $lifetime) {
                    ForEach(XauInviteLifetime.allCases, id: \.self) { value in
                        Text(verbatim: value.title).tag(value)
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("group.invite.expiry")
                if lifetime == .custom {
                    DatePicker("Data de validade", selection: $custom, in: Date()...,
                               displayedComponents: [.date, .hourAndMinute])
                        .accessibilityIdentifier("group.invite.customExpiry")
                }
            }
        } header: {
            Text("Validade do convite")
        } footer: {
            if pending != nil { Text("Retomar mantém o prazo original.") }
            else if lifetime == .never { Text("O convite permanece válido até ser utilizado ou revogado.") }
            else { Text("A adesão tem de ser concluída antes do fim do prazo.") }
        }
        .disabled(groups.busy)
    }
}

private struct XauGroupConversation: View {
    typealias Target = GroupResponse.MessageTarget

    let route: GroupPrivacy.Route
    private var id: String { route.room }
    @ObservedObject var groups: XauGroups
    @ObservedObject var directory: XauConversations
    @ObservedObject var profile: XauProfile
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @State private var draft = ""
    @State private var replying: Target?
    @State private var interruptedReply = false
    @State private var editing: Target?
    @State private var replacement = ""
    @State private var deleting: Target?
    @State private var moderating: Target?
    @State private var reportSheet: XauGroupReportSheet?
    @State private var information: Target?
    @State private var forwarding: Target?
    @State private var codeText: XauGroupCodeText?
    @State private var fileSheet: XauRoomFileSelection?
    @State private var sharing: MessageShare?
    @State private var revealing: Target?
    @State private var revealedText: String?
    @State private var issue: String?
    @State private var inviting = false
    @State private var showingInfo = false
    @State private var protection: XauGroupChallenge?
    @State private var confirmation: GroupResponse.Departure?
    @State private var covered = false
    @State private var visibleID: String?
    @State private var unavailable = false
    @State private var submitting = false
    @State private var session: UUID?
    @FocusState private var composing: Bool

    private var room: GroupResponse.Room? {
        guard profile.slotID == route.owner, groups.authorized(route) else { return nil }
        return groups.room(id)
    }
    private var inheritedStyle: ConversationTheme.Style {
        guard scene == .active, session != nil, room != nil, groups.owner == route.owner, groups.selected == id,
              let theme = profile.theme(for: route.owner) else { return .init() }
        return theme.style(dark: scheme == .dark)
    }
    private var canRetry: Bool { groups.pendingInvite(in: id) != nil }
    private var readTarget: GroupResponse.ReadTarget? {
        guard scene == .active, confirmation == nil, !showingInfo, !inviting, !unavailable, !covered,
              protection == nil, forwarding == nil, fileSheet == nil, reportSheet == nil,
              deleting == nil, moderating == nil, information == nil, sharing == nil, codeText == nil,
              let owner = profile.slotID, owner == groups.owner, let session, let visibleID,
              groups.selected == id, let room, room.unread > 0 else { return nil }
        return .init(account: owner, room: id, session: session, through: visibleID)
    }
    private var canSend: Bool {
        guard scene == .active, !interruptedReply, room?.writable == true, groups.selected == id,
              groups.owner == profile.slotID, !submitting, !groups.busy else { return false }
        if let editing { return current(editing)?.editable == true && editing.canReplace(with: replacement) }
        if let replying, current(replying)?.replyable != true { return false }
        return draft.utf8.count <= 12_000 && !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private var replyContext: String? {
        if interruptedReply { return "Resposta interrompida. Escolhe outra vez a mensagem ou cancela a resposta." }
        guard let replying else { return nil }
        guard let row = current(replying), row.replyable, let text = row.normalText else {
            return "Mensagem indisponível. Cancela a resposta ou escolhe outra mensagem."
        }
        return row.quoteAuthor + "\n" + String(text.prefix(240))
    }

    private func current(_ target: Target) -> GroupResponse.Row? {
        guard scene == .active, target.room == id, target.session == session,
              target.account == profile.slotID else { return nil }
        return groups.message(target)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let room, groups.owner == profile.slotID {
                if room.phase == .ready && room.mayInvite && groups.history.isEmpty {
                    Spacer()
                    Label("Convidar membros", systemImage: "person.2.circle.fill").font(.title2.bold())
                    Spacer()
                    XauXatPrimaryButton(label: "Adicionar membros", enabled: !groups.busy) { inviting = true }
                        .padding(.horizontal, 22).padding(.bottom, 12)
                    if let issue { Text(verbatim: issue).foregroundStyle(.red).font(.footnote) }
                } else {
                    if room.phase != .connected || room.connectingMembers || room.postingRestricted == true {
                        HStack(spacing: 9) {
                            if room.postingRestricted == true { Image(systemName: "lock") }
                            else if room.needsNetwork { ProgressView() }
                            Text(verbatim: room.detail)
                        }
                        .font(.subheadline).padding(10).background(.regularMaterial, in: Capsule())
                    }
                    if canRetry {
                        Button("Retomar convite") { inviting = true }
                            .disabled(groups.busy)
                            .padding(8)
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
                        if fileSheet == nil, groups.files.isActive(in: .group(id)) {
                            XauTransferStatus(transfers: groups.files.transfers)
                        }
                        composer
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(XauChatWallpaper(scheme: scheme, style: inheritedStyle).ignoresSafeArea())
        .environment(\.xauChatStyle, inheritedStyle.bubbleColors)
        .navigationBarHidden(false)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Button { showingInfo = true } label: {
                    VStack {
                        Text(verbatim: room?.title ?? "Grupo").font(.headline).lineLimit(1)
                        if let room, room.phase == .connected && !room.connectingMembers {
                            Text(verbatim: room.detail).font(.caption)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityHint("Informação do grupo")
            }
            ToolbarItem(placement: .navigationBarTrailing) {
                Menu {
                    if room?.departing == false && (room?.textOnly == false || room?.mayInvite == true || canRetry) {
                        Button(room?.hasBatch == true ? "Convites em espera" : canRetry ? "Retomar convite" : "Adicionar membros") {
                            if room?.mayInvite == true || room?.hasBatch == true || canRetry { inviting = true }
                            else { unavailable = true }
                        }
                    }
                    Button("Informação do grupo") { showingInfo = true }
                    if let scope = groups.reportScope, scope.session == session, scope.account == profile.slotID,
                       scope.room == id {
                        if groups.supportScope == scope {
                            Button {
                                guard scene == .active, groups.supportScope == scope, room != nil else { return }
                                composing = false
                                reportSheet = .init(scope: scope, kind: .memberSupport)
                            } label: { Label(scope.supportTitle, systemImage: "bubble.left.and.bubble.right") }
                            .accessibilityIdentifier("group.memberSupport")
                        }
                        Button {
                            guard scene == .active, groups.reportScope == scope, room != nil else { return }
                            composing = false
                            reportSheet = .init(scope: scope, kind: .inbox)
                        } label: { Label(scope.title, systemImage: "flag") }
                        .accessibilityIdentifier("group.reports")
                    }
                    if route.grant == nil {
                        Button(route.lock == nil ? "Trancar conversa" : "Destrancar conversa") {
                            composing = false
                            protection = XauGroupChallenge(.lock(id), groups: groups, profile: profile)
                        }.disabled(groups.busy || submitting)
                    }
                    Button(route.grant == nil ? "Arquivar" : "Mostrar") {
                        composing = false
                        protection = XauGroupChallenge(.archive(id, hidden: route.grant == nil),
                                                       groups: groups, profile: profile)
                    }.disabled(groups.busy || submitting)
                    if room?.departing == false {
                        Button(groups.departure?.title ?? "Sair do grupo", role: .destructive) {
                            guard let target = groups.departure, target.room == id, target.session == session else {
                                issue = "Aguarda a conclusão das ligações e dos convites em curso."
                                return
                            }
                            composing = false
                            confirmation = target
                        }.disabled(groups.busy || submitting)
                    }
                } label: { Image(systemName: "ellipsis.circle") }
                    .accessibilityLabel("Opções do grupo")
            }
        }
        .privacySensitive()
        .xauUnavailable($unavailable)
        .confirmationDialog(confirmation?.title ?? "Sair do grupo", isPresented: Binding(
            get: { confirmation != nil && scene == .active },
            set: { if !$0 { confirmation = nil } }
        ), titleVisibility: .visible, presenting: confirmation) { target in
            Button(target.title, role: .destructive) { confirmDeparture(target) }
            Button("Cancelar", role: .cancel) {}
        } message: { target in
            if target.action == .close {
                Text("Encerrar «\(room?.title ?? "este grupo")» para todos os membros? O histórico vai continuar disponível neste dispositivo.")
            } else {
                Text("Deixar de participar em «\(room?.title ?? "este grupo")»? O histórico vai continuar disponível neste dispositivo.")
            }
        }
        .onChange(of: scene) { if $0 != .active { confirmation = nil; clearActions() } }
        .onChange(of: profile.slotID) { _ in clearActions(); cancelReply(); draft = "" }
        .onChange(of: groups.owner) { _ in clearActions(); cancelReply(); draft = "" }
        .sheet(isPresented: $showingInfo) {
            NavigationView {
                XauGroupInformation(id: id, groups: groups, directory: directory, profile: profile) {
                    showingInfo = false
                }
            }.navigationViewStyle(.stack)
        }
        .sheet(isPresented: $inviting) {
            NavigationView {
                XauInviteGroupMember(id: id, groups: groups, directory: directory, profile: profile) {
                    inviting = false
                }
            }.navigationViewStyle(.stack)
        }
        .sheet(item: $protection) { XauGroupChallengeView(gate: $0) }
        .task(id: route.id) {
            guard profile.slotID == route.owner, groups.authorized(route) else { return }
            let ticket = await groups.select(route)
            if Task.isCancelled { groups.deselect(ticket) } else { session = ticket }
        }
        .onDisappear {
            if let session { groups.deselect(session) }
            session = nil
            confirmation = nil
            visibleID = nil
            clearActions()
        }
    }

    private func confirmDeparture(_ target: GroupResponse.Departure) {
        guard scene == .active, session == target.session, target.room == id,
              target.account == profile.slotID else { return }
        issue = nil
        Task {
            do {
                try await groups.leave(target)
                if session == target.session { draft = "" }
            } catch {
                if session == target.session { issue = groupFailure(error) }
            }
        }
    }

    private var messages: some View {
        XauGroupTimeline(
            lines: groups.selected == id && scene == .active && room != nil
                ? XauMessageGrouping.groupLines(groups.history) : [],
            covered: covered || showingInfo || inviting || scene != .active,
            visibleID: $visibleID,
            dismissKeyboard: { composing = false },
            row: { line, reader in bubble(line, reader: reader) }
        )
        .id(session)
        .task(id: readTarget) {
            guard let target = readTarget else { return }
            do { try await Task.sleep(nanoseconds: 160_000_000) } catch { return }
            guard target == readTarget else { return }
            await groups.markVisible(target)
        }
        .sheet(item: $information) { target in
            XauGroupMessageInfo(groups: groups, profile: profile, target: target)
        }
        .modifier(XauGroupReportPresenter(groups: groups, directory: directory, profile: profile,
                                          sheet: $reportSheet))
        .sheet(item: $forwarding) { target in
            XauForwardPicker(groups: groups, source: .group(target))
                .environmentObject(profile).environmentObject(directory)
        }
        .sheet(item: $codeText) { item in
            XauGroupCodeSheet(groups: groups, profile: profile, request: item) {
                codeText?.id == item.id && session == item.ticket && id == item.destination
            }
        }
        .sheet(item: $fileSheet) { item in filePresentation(item) }
        .sheet(item: Binding(get: { sharing }, set: { if $0 == nil { cancelShare() } })) { request in
            MessageShareSheet(request: request).privacySensitive()
        }
        .confirmationDialog("Eliminar mensagem?", isPresented: Binding(
            get: { deleting.flatMap(current) != nil },
            set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible, presenting: deleting) { target in
            Button("Eliminar para mim", role: .destructive) { change(target, action: .deleteLocal) }
            if target.row.retractable, current(target)?.retractable == true, room?.departing == false {
                Button("Eliminar para todos", role: .destructive) { change(target, action: .deleteEveryone) }
            }
            Button("Cancelar", role: .cancel) {}
        } message: { target in
            if target.row.retractable {
                Text("Consoante as definições do grupo, os outros membros poderão revelar uma mensagem marcada como eliminada.")
            }
        }
        .onChange(of: sharing?.available) { if $0 == false { cancelShare() } }
        .onChange(of: editing.flatMap(current)?.editable) { if $0 != true { cancelEdit() } }
        .onChange(of: revealing.flatMap(current)?.revealable) { if $0 != true { hide() } }
        .task(id: revealing) { await reveal() }
        .alert("Eliminar mensagem do membro?", isPresented: Binding(
            get: { moderating != nil },
            set: { if !$0 { moderating = nil } }
        ), presenting: moderating) { target in
            Button("Eliminar", role: .destructive) { change(target, action: .moderate) }
                .disabled(!canModerateSelection)
            Button("Cancelar", role: .cancel) {}
        } message: { _ in
            Text("A moderação será enviada aos membros. Se a eliminação completa estiver desativada, os membros poderão revelar a mensagem.")
        }
        .onChange(of: canModerateSelection) { if !$0 { moderating = nil } }
    }

    private var canModerateSelection: Bool {
        room?.mayModerateMessages == true && moderating.flatMap(current)?.moderatable == true
    }

    private func replyAction(_ row: GroupResponse.Row) -> (() -> Void)? {
        guard let account = profile.slotID, let session, !groups.busy, !submitting, editing == nil,
              row.replyable, room?.textOnly == false, room?.writable == true else { return nil }
        let target = Target(account: account, room: id, session: session, row: row)
        return { perform(.reply, on: target) }
    }

    @ViewBuilder
    private func quotePreview(_ quote: GroupResponse.Quote, for row: GroupResponse.Row, reader: EndlessScrollView<XauGroupScrollItem>) -> some View {
        if let preview = quote.preview(in: groups.history, for: row) {
            Button {
                guard scene == .active, groups.selected == id, groups.owner == profile.slotID,
                      groups.history.contains(where: { $0.id == preview.id && $0.normalText != nil }) else { return }
                guard let index = reader.listState.items.firstIndex(where: { $0.id == preview.id }) else { return }
                if UIAccessibility.isReduceMotionEnabled { reader.scrollToItem(index) }
                else { Task { await reader.scrollToItemAnimated(index) } }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: preview.author).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    Text(verbatim: MessageFormatting.preview(preview.text, truncated: true)).font(.subheadline).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityHint("Ir para a mensagem citada")
            .accessibilityIdentifier("group.message.quote")
        } else {
            Text("Mensagem indisponível").font(.subheadline).italic().foregroundStyle(.secondary)
        }
    }

    private var composer: some View {
        XauConversationComposer(draft: editing == nil ? $draft : $replacement,
                                focus: $composing, canSend: canSend,
                                submit: { [editing, replying] in
                                    if editing == self.editing && replying == self.replying { submit() }
                                },
                                unavailable: { unavailable = true },
                                original: editing?.row.normalText, cancelEdit: cancelEdit,
                                reply: replyContext, cancelReply: cancelReply,
                                protectText: { [session] in showCodeText(ticket: session) },
                                expressions: expressionScope, transfers: groups.files.transfers,
                                sendExpression: sendExpression,
                                covering: { covered = $0 },
                                pickAttachment: picker, sendVoice: sendVoice, supportsListenOnce: false,
                                textOnly: room?.textOnly == true)
            .id(session)
            .disabled((editing != nil || replying != nil) && submitting)
            .background(.regularMaterial)
    }

    private var allowsFiles: Bool {
        room?.textOnly == false && groups.filesEnabled && !groups.failed && groups.selected == id && groups.owner == profile.slotID &&
        room?.writable == true && editing == nil && replying == nil && !interruptedReply && !submitting
    }

    private var expressionScope: XauExpressionScope? {
        guard room?.textOnly == false, room?.writable == true, groups.selected == id,
              groups.owner == route.owner, let scope = profile.expressions, scope.owner == route.owner
        else { return nil }
        return scope
    }

    private var expressionTarget: XauGroupExpressionTarget? {
        guard allowsFiles, let session, let scope = expressionScope,
              groups.acceptsFiles(route, session: session) else { return nil }
        return .init(owner: route.owner, room: id, session: session, collection: scope.session)
    }

    private var sendExpression: ((XauPickedAttachment) async throws -> Void)? {
        guard let target = expressionTarget else { return nil }
        return { file in
            guard !Task.isCancelled, scene == .active, fileSheet == nil, codeText == nil,
                  !inviting, !showingInfo, protection == nil, forwarding == nil, reportSheet == nil,
                  target.accepts(file.kind, current: expressionTarget) else { throw PairedFailure.closed }
            try await groups.upload(file, caption: "", to: route, session: target.session, profile: profile)
        }
    }

    private var picker: (([XauPickedAttachment]) -> Void)? {
        guard allowsFiles, let session else { return nil }
        return { files in
            guard !files.isEmpty, allowsFiles else { return }
            showFiles(.send(files), ticket: session)
        }
    }

    private var sendVoice: ((XauPickedAttachment) async throws -> Void)? {
        guard allowsFiles, let session else { return nil }
        return { clip in
            guard allowsFiles, scene == .active, session == self.session, fileSheet == nil,
                  clip.kind == "voice" else { throw PairedFailure.closed }
            try await groups.upload(clip, caption: "", to: route, session: session, profile: profile)
        }
    }

    private func showFiles(_ action: XauRoomFileSelection.Action, ticket: UUID?) {
        guard let ticket, ticket == session, scene == .active, profile.slotID == route.owner,
              groups.acceptsFiles(route, session: ticket), !groups.busy, !submitting,
              fileSheet == nil, codeText == nil, !inviting, !showingInfo, deleting == nil,
              moderating == nil, information == nil, sharing == nil, forwarding == nil else { return }
        let item = XauRoomFileSelection(owner: route.owner, room: .group(id), session: ticket, action: action)
        guard accepts(item) else { return }
        composing = false
        issue = nil
        hide()
        fileSheet = item
    }

    private func accepts(_ item: XauRoomFileSelection) -> Bool {
        guard item.owner == profile.slotID, item.owner == route.owner, item.room == .group(id),
              session == item.session, groups.acceptsFiles(route, session: item.session) else { return false }
        switch item.action {
        case .send: return allowsFiles
        case .open(let row):
            return current(Target(account: item.owner, room: id, session: item.session, row: row))?.file?.available == true
        }
    }

    private func inlineMedia(_ row: GroupResponse.Row) -> XauInlineMedia? {
        guard let session, let file = row.file, file.offersInlineAction(caption: row.text) else { return nil }
        let target = Target(account: route.owner, room: id, session: session, row: row)
        @MainActor func valid() -> Bool {
            directory.calls.current == nil && !covered && !unavailable && !showingInfo && !inviting &&
                fileSheet == nil && codeText == nil && protection == nil && confirmation == nil && deleting == nil && moderating == nil &&
                reportSheet == nil && sharing == nil && forwarding == nil && information == nil &&
                groups.acceptsFiles(route, session: session) && current(target)?.file == file
        }
        guard valid() else { return nil }
        let access = profile.expressions.map { scope in
            XauStickerAccess(scope: scope) {
                valid() && scope.owner == route.owner && profile.expressions === scope
            }
        }
        return XauInlineMedia(sticker: access) {
            guard valid() else { throw PairedFailure.closed }
            let data = try await groups.download(target)
            guard valid() else { throw PairedFailure.closed }
            return data
        }
    }

    private func stickerAccess(_ item: XauRoomFileSelection) -> XauStickerAccess? {
        guard case let .open(row) = item.action, row.file?.sticker(caption: row.text) == true,
              let scope = profile.expressions, scope.owner == item.owner else { return nil }
        return XauStickerAccess(scope: scope) {
            scene == .active && fileSheet?.id == item.id && accepts(item) && profile.expressions === scope
        }
    }

    private func gallery(_ item: XauRoomFileSelection) -> XauRoomGallery? {
        guard case .open = item.action else { return nil }
        @MainActor func target(_ row: GroupResponse.Row) -> Target? {
            guard fileSheet?.id == item.id, accepts(item) else { return nil }
            let candidate = Target(account: item.owner, room: id, session: item.session, row: row)
            guard current(candidate)?.file?.available == true else { return nil }
            return candidate
        }
        return XauRoomGallery(rows: { groups.history }, permits: { target($0) != nil }) { row in
            guard let request = target(row) else { throw PairedFailure.closed }
            return try await groups.download(request)
        }
    }

    private func filePresentation(_ item: XauRoomFileSelection) -> some View {
        XauRoomFileSheet(store: groups, selection: item, recipient: room?.title ?? "Grupo",
                         transfers: groups.files.transfers, sticker: stickerAccess(item), gallery: gallery(item), current: {
            fileSheet?.id == item.id && accepts(item)
        }, upload: { file, caption in
            guard fileSheet?.id == item.id, accepts(item) else { throw PairedFailure.closed }
            do {
                try await groups.upload(file, caption: caption, to: route, session: item.session, profile: profile)
            } catch {
                if session == item.session, (error as? PairedFailure) == .uncertain {
                    issue = attachmentIssue(error, sending: true)
                }
                throw error
            }
        }, download: { row in
            guard fileSheet?.id == item.id, accepts(item) else { throw PairedFailure.closed }
            return try await groups.download(Target(account: item.owner, room: id, session: item.session, row: row))
        })
    }

    private func showCodeText(ticket: UUID?, row: GroupResponse.Row? = nil) {
        guard let ticket, ticket == session, let owner = profile.slotID, owner == groups.owner,
              scene == .active, groups.selected == id, !submitting, codeText == nil, fileSheet == nil, !inviting,
              !showingInfo, deleting == nil, moderating == nil, information == nil, sharing == nil else { return }
        let selection = XauGroupCodeText(owner: owner, ticket: ticket, destination: id)
        let request: XauGroupCodeText
        if let row {
            guard let opened = selection.opening(row.id, text: row.codeText) else {
                issue = "Não foi possível abrir o conteúdo protegido."
                return
            }
            request = opened
        } else {
            guard !groups.busy, editing == nil, replying == nil, !interruptedReply else { return }
            request = selection
        }
        guard groups.acceptsCodeText(request) else { return }
        hide()
        composing = false
        issue = nil
        codeText = request
    }

    private func bubble(_ line: XauMessageGrouping.GroupLine, reader: EndlessScrollView<XauGroupScrollItem>) -> some View {
        let row = line.row
        let reactions = GroupResponse.ReactionList(row)
        return VStack(alignment: .leading, spacing: 4) {
            if line.showsAuthor {
                Text(verbatim: row.name ?? "Membro").font(.caption).foregroundStyle(.secondary)
                    .lineLimit(2).padding(.leading, 48).padding(.top, 3)
            }
            HStack(alignment: .top, spacing: 10) {
                if !row.outgoing {
                    if line.showsAuthor { XauXatAvatar(placement: .member, image: nil) }
                    else { Color.clear.frame(width: 34, height: 1).accessibilityHidden(true) }
                }
                XauReplyGesture(outgoing: row.outgoing, reply: replyAction(row)) {
                    groupMessage(row, reader: reader)
                } reactions: {
                    if !reactions.badges.isEmpty || reactions.pending, let session, let account = profile.slotID {
                        let target = Target(account: account, room: id, session: session, row: row)
                        XauGroupReactionStrip(reactions: reactions, outgoing: row.outgoing) { emoji in
                            perform(.react(emoji), on: target)
                        }
                        .disabled(groups.busy || submitting)
                        .padding(.bottom, 4)
                    }
                }
                .modifier(XauBubbleRow(outgoing: row.outgoing))
            }
        }
    }

    private func groupMessage(_ row: GroupResponse.Row, reader: EndlessScrollView<XauGroupScrollItem>) -> some View {
        let sticker = groups.filesEnabled && room?.phase.canReadFiles == true && row.quote == nil &&
            row.forwarded != true && row.file?.inlineSticker(caption: row.text) == true
        let emoji = row.quote == nil && row.forwarded != true ? row.normalText.flatMap(XauEmojiText.init) : nil
        let meta = XauMessageMeta(status: row.status, edited: row.edited,
                                  time: row.date?.formatted(date: .omitted, time: .shortened))
        let overlaid = XauMessageMeta.overlays(received: !row.outgoing, sticker: sticker, empty: meta.isEmpty,
                                               text: row.normalText, card: false)
        let message = XauBubbleContent(meta: meta, overlaid: overlaid, sticker: sticker, emoji: emoji) {
            if row.hidden {
                Text(verbatim: row.placeholder).italic()
                if row.revealable, let revealing, revealing.id == row.id,
                   current(revealing) != nil, let revealedText {
                    if XauHistory.Message.protectedContent(revealedText) { Text("Conteúdo protegido").italic() }
                    else { XauMessageLinks(text: revealedText, allowsLinks: false) }
                }
            } else if row.attachment != nil {
                XauRoomFileBubble(row: row, enabled: groups.filesEnabled && room?.phase.canReadFiles == true,
                                  media: inlineMedia(row)) {
                    [session] in showFiles(.open(row), ticket: session)
                }
                .disabled(groups.busy || submitting)
            } else if let text = row.normalText {
                XauMessageLinks(text: text, reserve: overlaid ? meta.reserve : "")
                    .fixedSize(horizontal: false, vertical: true)
            }
            else if row.codeText != nil {
                XauCodeTextButton { [session] in showCodeText(ticket: session, row: row) }
            }
            else { Text("Conteúdo protegido").italic() }
        }
        return Group {
            if let quote = row.quote, row.normalText != nil {
                XauBubbleHeader(outgoing: row.outgoing) {
                    quotePreview(quote, for: row, reader: reader)
                } content: { message }
            } else if row.forwarded == true, row.normalText != nil {
                XauBubbleHeader(outgoing: row.outgoing) { XauForwardedLine() } content: { message }
            } else {
                message
            }
        }
        .modifier(XauBubbleFrame(outgoing: row.outgoing, sticker: sticker, bottom: 5,
                                 sending: row.outgoing && !row.hidden && (row.state == "queued" || row.state == "sending") &&
                                    row.file?.hidesTail(caption: row.text) != true,
                                 bareEmoji: !row.outgoing && emoji != nil))
        .environment(\.xauBubbleSent, row.bubbleSent)
        .contextMenu {
            if let session, let account = profile.slotID, !groups.busy, !submitting {
                let target = Target(account: account, room: id, session: session, row: row)
                if current(target) != nil {
                    XauGroupMessageMenu(row: row, revealed: revealing?.id == row.id,
                                        canEdit: editing == nil && replying == nil && !interruptedReply && room?.writable == true,
                                        canReply: replyAction(row) != nil,
                                        mayModerate: room?.mayModerateMessages == true,
                                        mayReport: groups.reportDestination(target) != nil) { action in
                        perform(action, on: target)
                    }
                }
            }
        }
    }

    private func perform(_ action: XauGroupMessageMenu.Action, on target: Target) {
        guard !groups.busy, !submitting, let row = current(target) else { return }
        issue = nil
        switch action {
        case .unavailable: unavailable = true
        case .react(let emoji):
            guard (try? target.reaction(emoji, live: row)) != nil else { return }
            submitting = true
            Task {
                defer { submitting = false }
                guard current(target) != nil else { return }
                do { try await groups.react(emoji, to: target) }
                catch { if current(target) != nil { issue = groupFailure(error) } }
            }
        case .reply:
            guard editing == nil, room?.writable == true, row.replyable else { return }
            interruptedReply = false
            replying = target
            composing = true
        case .edit:
            guard editing == nil, replying == nil, !interruptedReply, room?.writable == true, row.editable else { return }
            replacement = row.text
            editing = target
            composing = true
        case .information:
            composing = false
            information = target
        case .forward:
            guard groups.forwardSource(target) != nil else {
                issue = "Não é possível reencaminhar a partir de uma conversa protegida."
                return
            }
            composing = false
            forwarding = target
        case .erase:
            composing = false
            deleting = target
        case .moderate:
            guard row.moderatable, room?.mayModerateMessages == true else { return }
            composing = false
            moderating = target
        case .report:
            guard let scope = groups.reportScope, let destination = groups.reportDestination(target) else { return }
            composing = false
            reportSheet = .init(scope: scope, kind: destination == .support ? .support(target) : .reason(target))
        case .hide: hide()
        case .reveal:
            guard row.revealable else { return }
            revealedText = nil
            revealing = target
        case .share, .copy:
            guard row.normalText != nil, sharing == nil else { return }
            let request = MessageShare { [weak groups, weak profile] in
                guard profile?.slotID == target.account else { return nil }
                return groups?.message(target)?.normalText
            }
            if action == .share {
                guard request.available else { return }
                composing = false
                sharing = request
            } else {
                request.copy { UIPasteboard.general.setItems($0, options: $1) }
            }
        }
    }

    private func reveal() async {
        guard let target = revealing, current(target)?.revealable == true else { return }
        do {
            let result = try await groups.messageDetail(target, action: .reveal)
            guard !Task.isCancelled, target == revealing, current(target)?.revealable == true else { return }
            revealedText = result.text
        } catch {
            guard !Task.isCancelled, target == revealing, current(target) != nil else { return }
            hide()
            issue = groupFailure(error)
        }
    }

    private func hide() { revealedText = nil; revealing = nil }
    private func cancelEdit() { editing = nil; replacement = "" }
    private func cancelReply() { replying = nil; interruptedReply = false }
    private func cancelShare() { sharing?.cancel(); sharing = nil }
    private func clearActions() {
        fileSheet = nil
        forwarding = nil
        codeText = nil
        cancelShare()
        cancelEdit()
        if replying != nil { interruptedReply = true; replying = nil }
        hide()
        deleting = nil
        moderating = nil
        reportSheet?.permit.revoke()
        reportSheet = nil
        information = nil
    }

    private func change(_ target: Target, action: Target.Action, text: String? = nil) {
        guard !submitting, !groups.busy, current(target) != nil else { return }
        issue = nil
        submitting = true
        Task {
            defer { submitting = false }
            guard current(target) != nil else { return }
            do {
                try await groups.changeMessage(target, action: action, text: text)
                if editing == target { cancelEdit() }
                if revealing == target { hide() }
            } catch {
                if session == target.session, target.account == profile.slotID {
                    issue = groupFailure(error)
                }
            }
        }
    }

    private func submit() {
        guard canSend, let owner = profile.slotID else { return }
        if let editing { change(editing, action: .edit, text: replacement); return }
        let value = draft
        let target = replying
        let ticket = session
        submitting = true
        issue = nil
        Task {
            defer { submitting = false }
            guard scene == .active, owner == profile.slotID, let ticket, ticket == session,
                  target == replying else { return }
            do {
                try await groups.post(value, to: id, profile: profile, replyingTo: target)
                guard owner == profile.slotID, ticket == session else { return }
                if draft.utf8.elementsEqual(value.utf8) { draft = "" }
                if target == replying || (target != nil && interruptedReply && draft.isEmpty) { cancelReply() }
            } catch {
                if owner == profile.slotID, ticket == session { issue = groupFailure(error) }
            }
        }
    }
}

// LazyVStack prefetches off-screen rows. Only the lowest visible bottom
// edge can advance the read marker, including in a very tall message.
struct GroupReadEdge: PreferenceKey {
    struct Edge: Equatable {
        let id: String
        let y: CGFloat
    }
    static var defaultValue: Edge? { nil }
    static func value(_ id: String, bottom: CGFloat, height: CGFloat) -> Edge? {
        guard bottom > 0, bottom <= height else { return nil }
        return Edge(id: id, y: bottom)
    }
    static func reduce(value: inout Edge?, nextValue: () -> Edge?) {
        if let next = nextValue(), next.y > (value?.y ?? 0) { value = next }
    }
}
