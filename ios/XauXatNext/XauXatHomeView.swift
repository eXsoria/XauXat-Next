// Adaptado de XauXatHomeView.swift, eXsoria/XauXat 141caa446 (build 368).
// 2026-12-22 · Perfil local e conversa persistente do motor Next. Ver ios/NOTICE.md.
// Interface de eXsoria/XauXat 8d263036, XauXatHomeView.swift (AGPL-3.0-only).
import SwiftUI

@main
struct XauXatNextApp: App {
    @UIApplicationDelegateAdaptor(XauNotificationDelegate.self) private var notifications
    @StateObject private var profile = XauProfile()
    @StateObject private var directory = XauConversations()
    @State private var invitations = InvitationInbox()
    @AppStorage("XauXatTheme") private var theme: XauXatThemeMode = .system
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if let name = profile.name {
                    XauXatHomeView(name: name, profile: profile, directory: directory, shares: directory.shares,
                                   invitations: $invitations, theme: $theme)
                        .id(profile.identityGeneration)
                } else {
                    XauXatWelcomeView(profile: profile, access: directory.access)
                }
            }
            .preferredColorScheme(theme.scheme)
            .onChange(of: profile.identityGeneration) { _ in invitations = InvitationInbox() }
            .onOpenURL { url in
                invitations.receive(url.absoluteString, owner: profile.slotID)
            }
            .onAppear {
                DispatchQueue.global(qos: .utility).async { XauDocumentExport.cleanPreviousSession() }
                profile.voiceCalls = directory.calls
                notifications.coordinator = directory.notifications
                XauXatPlusEntitlements.shared.start()
            }
            .overlay { if phase != .active { XauXatOpeningView(showsProgress: false) } }
            .onChange(of: phase) { phase in
                if phase == .active { XauXatPlusEntitlements.shared.becameActive() }
                if phase == .inactive { directory.groups.endProtectedAccess() }
                if phase == .background { invitations = InvitationInbox(); directory.suspend(); profile.lock() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
                invitations = InvitationInbox()
                directory.suspend()
                profile.lock()
            }
        }
    }
}

private struct NewChatRoute: Identifiable {
    let chat: PairedConversation
    let scan: Bool
    var invitation: String? = nil
    let id = UUID()
}

private struct XauXatHomeView: View {
    let name: String
    @ObservedObject var profile: XauProfile
    @ObservedObject var directory: XauConversations
    @ObservedObject var shares: XauIncomingShare
    @Binding var invitations: InvitationInbox
    @Binding var theme: XauXatThemeMode
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var phase
    @State private var tab: XauXatTab = .chats
    @State private var atCapacity = false
    @State private var addingGroup = false
    @State private var route: NewChatRoute?
    private var palette: XauXatPalette { XauXatPalette(colorScheme) }

    private var selectedTab: Binding<XauXatTab> {
        Binding(get: { tab }, set: { next in
            // TabView can retain the page and its navigation stack on iOS 26.
            if tab == .groups && next != .groups { directory.groups.endProtectedAccess() }
            tab = next
        })
    }

    var body: some View {
        NavigationView {
            XauXatBottomNavigation(palette: palette, selection: selectedTab,
                                    unreadCounts: (phase == .active ? directory.unreadCount : 0,
                                                   phase == .active && directory.groups.owner == profile.slotID
                                                   ? directory.groups.unreadCount : 0)) { page in
                VStack(spacing: 0) {
                    XauXatHeader(
                        showsMask: page != .settings, palette: palette,
                        action: page == .settings ? nil : { add(scan: false, fromGroups: page == .groups) },
                        qrAction: page == .settings ? nil : { add(scan: true) }
                    )
                    .disabled(directory.restoring)
                    if page == .notes { title(page) }
                    content(page)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                .background(palette.background.ignoresSafeArea())
            }
            .navigationBarHidden(true)
        }
        .navigationViewStyle(.stack)
        .environmentObject(profile)
        .environmentObject(directory)
        .environment(\.xauOpenChatInvite) { raw in
            guard phase == .active, let owner = profile.slotID, profile.name != nil else { return }
            invitations.receiveFromChat(raw, owner: owner)
        }
        .modifier(XauReceiveShares(shares: directory.shares, directory: directory))
        .modifier(XauCallOverlay(calls: directory.calls, owner: profile.slotID))
        .tint(palette.ink)
        .sheet(isPresented: $addingGroup) {
            NavigationView {
                XauCreateGroup(groups: directory.groups, directory: directory, profile: profile) {
                    addingGroup = false
                    tab = .groups
                }
            }
            .navigationViewStyle(.stack)
            .tint(palette.ink)
        }
        .sheet(item: $route) { target in
            XauNewChat(name: name, chat: target.chat, directory: directory, scan: target.scan,
                       invitation: target.invitation) {
                route = nil
                tab = .groups
            }
                .environmentObject(profile)
                .task(id: phase) {
                    if phase == .active { await directory.prepare(target.chat, profile: profile) }
                }
        }
        .alert("Limite de conversas", isPresented: $atCapacity) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Esta versão permite até \(XauContactSlots.count) conversas ou convites em simultâneo. Podes cancelar um convite pendente para libertar espaço.")
        }
        .task(id: phase) {
            if phase == .active { await directory.activate(profile) }
        }
        .task(id: pendingInvitation) {
            guard !Task.isCancelled, let id = pendingInvitation, let account = profile.slotID,
                  let text = invitations.take(id, for: account) else { return }
            guard let session = directory.available() else { atCapacity = true; return }
            route = NewChatRoute(chat: session, scan: false, invitation: text)
        }
    }

    private var pendingInvitation: UUID? {
        guard phase == .active, !directory.restoring, !addingGroup, route == nil,
              profile.name != nil, profile.slotID != nil, shares.sheet == nil, !atCapacity else { return nil }
        return invitations.pendingID
    }

    private func add(scan: Bool, fromGroups: Bool = false) {
        guard route == nil, !directory.restoring else { return }
        guard let session = directory.available() else {
            // Group creation does not require a separate direct contact slot.
            if fromGroups { addingGroup = true } else { atCapacity = true }
            return
        }
        route = NewChatRoute(chat: session, scan: scan)
    }

    @ViewBuilder private func content(_ page: XauXatTab) -> some View {
        switch page {
        case .settings:
            XauXatSettingsHome(name: name, account: profile, directory: directory, theme: $theme) {
                invitations = InvitationInbox()
                directory.lock()
                profile.lock(automatic: false)
            }
        case .notes:
            XauXatVaultView(directory: directory)
        case .groups:
            XauGroupsPage(groups: directory.groups, directory: directory, profile: profile,
                          palette: palette, create: { add(scan: false, fromGroups: true) })
        case .chats, .contacts:
            XauThreadList(page: page, directory: directory, palette: palette,
                          create: { add(scan: false) }, resume: { route = NewChatRoute(chat: $0, scan: false) })
        }
    }

    private func title(_ page: XauXatTab) -> some View {
        Text(page.title)
            .accessibilityAddTraits(.isHeader)
            .font(.system(size: 32, weight: .bold))
            .foregroundStyle(palette.ink)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 22)
            .padding(.top, 4)
            .padding(.bottom, 18)
    }
}

struct XauXatListTitle: View {
    let title: LocalizedStringKey
    let palette: XauXatPalette
    let searchRevealed: Bool
    let relayNotice: XauXatRelayNotice.Level?

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .accessibilityAddTraits(.isHeader)
                .font(.system(size: 32, weight: .bold))
                .foregroundStyle(palette.ink)
                .lineLimit(1)
                .layoutPriority(1)
            Spacer(minLength: 0)
            // Beside the title, so the rows do not move when relays connect.
            if relayNotice == .connecting {
                XauXatRelayNotice(level: .connecting, palette: palette)
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 4)
        .padding(.bottom, searchRevealed || relayNotice == .unstable ? 18 : 6)
    }
}

struct XauXatRelayNotice: View {
    enum Level { case connecting, unstable }
    let level: Level
    let palette: XauXatPalette

    var body: some View {
        switch level {
        case .connecting:
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .tint(palette.muted)
                Text("A ligar aos servidores…")
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(palette.muted)
                    .lineLimit(2)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxHeight: 38)
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("xauxat.relayNotice.connecting")
        case .unstable:
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(palette.ink)
                    .padding(.top, 1)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text("A restabelecer a ligação aos servidores")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.ink)
                    Text("As mensagens podem chegar com atraso. Mantém o XauXat aberto durante a ligação.")
                        .font(.system(size: 13, weight: .regular))
                        .foregroundStyle(palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(
                palette.surface,
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("xauxat.relayNotice.unstable")
        }
    }
}

private struct XauThreadList: View {
    let page: XauXatTab
    @ObservedObject var directory: XauConversations
    let palette: XauXatPalette
    let create: () -> Void
    let resume: (PairedConversation) -> Void
    @State private var query = ""
    @State private var searching = false
    @State private var selection: Set<UUID>?
    @EnvironmentObject private var profile: XauProfile
    @Environment(\.scenePhase) private var scene
    @State private var confirming = false
    @State private var pending: XauThreadBatch?
    @State private var challenge: XauThreadBatch?

    private func needsRelay(_ chat: PairedConversation) -> Bool {
        guard chat.stage == .ready, let snapshot = chat.snapshot else { return false }
        return snapshot.phase.runsWorkers
    }

    private var relayNotice: XauXatRelayNotice.Level? {
        guard page == .chats else { return nil }
        let relays = directory.sessions.filter { needsRelay($0) }
        if relays.contains(where: { $0.receivingIssue || $0.sendingIssue }) { return .unstable }
        return relays.contains(where: { !$0.connected }) ? .connecting : nil
    }

    @MainActor private func reconnect() {
        guard scene == .active, !directory.restoring, let owner = profile.slotID,
              directory.calls.current == nil, !Task.isCancelled else { return }
        // Reuse the current account's existing Tor subscriptions.
        // Leave healthy conversations and in-flight calls alone.
        for chat in directory.notificationContacts(for: owner)
            where !chat.isArchived && !chat.busy && needsRelay(chat) {
            if !chat.connected || chat.sendingIssue || chat.receivingIssue {
                EmbeddedTor.shared.retry(chat.subscriptionID)
            } else if chat.snapshot?.awaitingPeer == true {
                chat.checkInvitation()
            }
        }
    }

    var body: some View {
        let visible = entries(page)
        let eligible = visible.filter { !$0.isConversationLocked && $0.snapshot?.phase.hasHistory == true }.map(\.subscriptionID)
        VStack(spacing: 0) {
            if page == .contacts {
                // XauXatContactsView places selection above the title.
                selectionBar(eligible)
                Text(page.title)
                    .accessibilityAddTraits(.isHeader)
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(palette.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 22)
                    .padding(.top, 4)
                    .padding(.bottom, searching ? 18 : 6)
            } else {
                XauXatListTitle(title: page.title, palette: palette,
                                searchRevealed: searching, relayNotice: relayNotice)
                selectionBar(eligible)
                if relayNotice == .unstable {
                    XauXatRelayNotice(level: .unstable, palette: palette)
                        .padding(.horizontal, 22)
                        .padding(.bottom, 12)
                        .transition(.opacity)
                }
            }
            if searching {
                searchBar
                    .transition(
                        .asymmetric(
                            insertion: .move(edge: .top).combined(with: .opacity),
                            removal: .move(edge: .top).combined(with: .opacity)
                        )
                    )
            }

            if visible.isEmpty && term.isEmpty {
                if directory.restoring && page != .groups {
                    ProgressView().padding()
                } else {
                    emptyState
                        .offset(y: page == .contacts ? -5 : 0)
                        .contentShape(Rectangle())
                        .modifier(searchPull)
                }
            } else {
                if page == .chats {
                    list(visible)
                        .refreshable { await reconnect() }
                } else {
                    list(visible)
                }
            }
        }
        .animation(.easeOut(duration: 0.20), value: relayNotice)
        .onChange(of: eligible) { ids in
            // A successful checkpoint can remove its row before the operation
            // returns. Only completion advances an authorized selection.
            if challenge == nil { selection?.formIntersection(ids) }
        }
        .onChange(of: scene) { if $0 != .active { cancelDeletion() } }
        .onChange(of: profile.slotID) { _ in reset() }
        .onChange(of: page) { _ in reset() }
        .onDisappear { reset() }
        .alert(pending.map { "\($0.action.rawValue) os itens selecionados?" } ?? "Seleção indisponível",
               isPresented: $confirming) {
            if let pending {
                Button("\(pending.action.rawValue) (\(pending.ids.count))",
                       role: pending.action == .archive ? nil : .destructive) {
                    if scene == .active, selection == pending.ids { challenge = pending }
                    self.pending = nil
                }
                Button("Cancelar", role: .cancel) { self.pending = nil }
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: {
            if let pending {
                Text(verbatim: pending.explanation)
            } else {
                Text("Verifica se há conversas vazias ou alterações por confirmar. Nenhum item foi alterado.")
            }
        }
        .sheet(item: $challenge, onDismiss: reconcileSelection) { batch in
            XauDeletionPIN(owner: batch.owner, ready: true, action: batch.action.rawValue) { pin in
                try await submit(batch, pin: pin)
            }
        }
    }

    private func list(_ visible: [PairedConversation]) -> some View {
        // Keep the local disambiguator when two peers share a display name.
        let names = visible.compactMap { $0.snapshot?.contactName.localizedLowercase }
        let counts = Dictionary(names.map { ($0, 1) }, uniquingKeysWith: +)
        return ScrollView {
            LazyVStack(spacing: 0) {
                if visible.isEmpty {
                    noResults
                } else {
                    ForEach(visible, id: \.subscriptionID) { chat in
                        let name = chat.snapshot?.contactName.localizedLowercase ?? ""
                        row(chat, in: page, duplicate: counts[name, default: 0] > 1)
                    }
                }
            }
            .padding(.horizontal, 22)
        }
        .modifier(searchPull)
    }

    private func reconcileSelection() {
        let visible = entries(page).filter { !$0.isConversationLocked && $0.snapshot?.phase.hasHistory == true }
        selection?.formIntersection(visible.map(\.subscriptionID))
    }

    @MainActor
    private func submit(_ batch: XauThreadBatch, pin: String) async throws -> String? {
        let error = try await batch.submit(pin, profile: profile, directory: directory, selected: {
            guard challenge?.id == batch.id, scene == .active,
                  page == (batch.contacts ? .contacts : .chats) else { return nil }
            return selection
        }, visible: { id in
            entries(page).first { $0.subscriptionID == id }
        }, completed: { id in
            if challenge?.id == batch.id { selection?.remove(id) }
        })
        if error == nil, challenge?.id == batch.id { selection = nil }
        return error
    }

    private func confirm(_ action: XauThreadBatch.Action) {
        guard scene == .active, let selection, !selection.isEmpty, challenge == nil else { return }
        pending = XauThreadBatch(action, contacts: page == .contacts, selected: selection, in: entries(page),
                                 directory: directory, profile: profile)
        confirming = true
    }

    private func cancelDeletion() {
        confirming = false
        pending = nil
        challenge = nil
    }

    private func reset() {
        cancelDeletion()
        query = ""
        searching = false
        selection = nil
    }

    @ViewBuilder private func selectionBar(_ ids: [UUID]) -> some View {
        if let selected = selection {
            HStack {
                Button("Cancelar") { selection = nil }
                Spacer()
                Button("Selecionar tudo") { selection = Set(ids) }
                Spacer()
                Menu {
                    Button { confirm(.archive) } label: {
                        Label("Arquivar conversas", systemImage: "archivebox")
                    }
                    .accessibilityIdentifier("thread.selection.archive")
                    Button(role: .destructive) { confirm(.clear) } label: {
                        Label("Limpar histórico", systemImage: "text.badge.minus")
                    }
                    .accessibilityIdentifier("thread.selection.clear")
                } label: {
                    Image(systemName: "ellipsis.circle").frame(width: 40, height: 44)
                }
                .accessibilityLabel("Mais ações")
                .disabled(selected.isDisjoint(with: ids))
                Button(role: .destructive) { confirm(.delete) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "trash")
                        Text("(\(selected.intersection(ids).count))")
                    }
                    .frame(minHeight: 44)
                }
                .accessibilityLabel(page == .contacts ? "Apagar contactos" : "Apagar conversas")
                .disabled(selected.isDisjoint(with: ids))
                .accessibilityIdentifier("thread.selection.delete")
            }
            .font(.subheadline)
            .padding(.horizontal, 22)
            .frame(minHeight: 44)
        }
    }

    @ViewBuilder private var emptyState: some View {
        switch page {
        case .contacts:
            XauXatEmptyState(palette: palette, title: "Ainda não tens contactos.",
                             subtitle: "Cria um código QR privado para te ligares a alguém.", action: create)
        default:
            XauXatEmptyState(palette: palette, title: "Ainda não tens conversas.",
                             subtitle: "O teu espaço privado começa aqui.", action: create)
        }
    }

    private var noResults: some View {
        VStack(spacing: 8) {
            Text(page == .contacts ? "Nenhum contacto encontrado." : "Sem resultados")
                .font(.system(size: 16, weight: .semibold)).foregroundStyle(palette.ink)
            Text(page == .contacts ? "Tenta outro nome." : page == .groups
                 ? "Não há grupos que correspondam à pesquisa." : "Nenhuma conversa corresponde à pesquisa.")
                .font(.system(size: 14)).foregroundStyle(palette.muted)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 30)
    }

    private var searchPull: XauSearchPull {
        XauSearchPull(searching: $searching, query: query)
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(palette.muted)

            TextField(page == .contacts ? "Pesquisar contactos" : "Pesquisar conversas", text: $query)
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(palette.ink)
                .tint(palette.ink)
                .textInputAutocapitalization(page == .contacts ? .never : .sentences)
                .autocorrectionDisabled()
                .privacySensitive()
                .submitLabel(.search)
                .accessibilityIdentifier("xauxat.search")

            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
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
        .background(
            palette.surface,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .padding(.horizontal, 22)
        .padding(.bottom, 12)
    }

    private var term: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func entries(_ page: XauXatTab) -> [PairedConversation] {
        guard page != .groups else { return [] }
        let query = term
        let matches = directory.sessions.filter { chat in
            if page == .contacts && (chat.isConversationLocked || chat.snapshot?.phase != .active) { return false }
            guard let item = chat.snapshot else {
                return query.isEmpty && [.missing, .unavailable, .uncertain].contains(chat.stage)
            }
            if !item.phase.hasHistory { return page == .chats && query.isEmpty }
            if item.phase == .blocked && page != .chats { return false }
            if page == .chats && !item.listedInChats(locked: chat.isConversationLocked) { return false }
            return item.matchesContactName(query, contacts: page == .contacts)
        }
        guard page == .contacts else { return matches }
        // The original contacts view follows the chat feed. Next keeps
        // sessions in local slot order, so use visible activity as the key.
        return matches.sorted {
            ($0.snapshot?.rows.last?.createdAt ?? .distantPast) > ($1.snapshot?.rows.last?.createdAt ?? .distantPast)
        }
    }

    @ViewBuilder private func row(_ chat: PairedConversation, in page: XauXatTab, duplicate: Bool) -> some View {
        if let thread = chat.snapshot {
            if thread.phase.hasHistory {
                let id = chat.subscriptionID
                let label = XauXatChatRow(localNumber: duplicate ? chat.localNumber : nil,
                                          snapshot: thread,
                                          unread: page == .chats ? chat.unreadCount : 0,
                                          contactStyle: page == .contacts, locked: chat.isConversationLocked,
                                          muted: chat.mute == .muted)
                if selection != nil && chat.isConversationLocked {
                    label.disabled(true)
                } else if let selected = selection {
                    let checked = selected.contains(id)
                    HStack(spacing: 8) {
                        Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                        label.allowsHitTesting(false)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        guard !chat.isConversationLocked, !chat.isArchived else { return }
                        if checked { selection?.remove(id) }
                        else { selection?.insert(id) }
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(Text(verbatim: duplicate ? "\(thread.contactName) #\(chat.localNumber)" : thread.contactName))
                    .accessibilityAddTraits(checked ? [.isButton, .isSelected] : [.isButton])
                } else {
                    XauThreadDestination(chat: chat, palette: palette,
                                         contactStyle: page == .contacts, label: label)
                        .contextMenu {
                            if !chat.isConversationLocked {
                                Button {
                                    if !chat.isConversationLocked { selection = [id] }
                                } label: {
                                    Label("Selecionar mais", systemImage: "checkmark.circle")
                                }
                            }
                        }
                }
            } else {
                Button { resume(chat) } label: {
                    pendingContact(thread, number: chat.localNumber)
                }
                .buttonStyle(.plain)
            }
        } else {
            VStack {
                XauContactNumber(number: chat.localNumber)
                XauConnectionStatus(chat: chat)
            }.padding()
        }
    }

    // ContactConnectionView and ContactRequestView, eXsoria/XauXat 8d263036.
    private func pendingContact(_ thread: PairedSnapshot, number: Int) -> some View {
        let request = thread.phase == .consent
        return HStack(spacing: 8) {
            Group {
                if request {
                    XauXatAvatar(placement: .row, image: thread.photo?.thumbnail)
                } else {
                    Image(systemName: thread.phase == .inviting ? "link.badge.plus" : "link")
                        .resizable()
                        .scaledToFill()
                        .frame(width: 48, height: 48)
                        .foregroundColor(palette.raised)
                }
            }
            .frame(width: 63, height: 63)
            .padding(.leading, 4)
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .top) {
                    Group {
                        if thread.name.isEmpty { Text(pendingTitle(thread)) }
                        else { Text(verbatim: thread.name) }
                    }
                    .font(.title3)
                    .bold()
                    .allowsTightening(false)
                    .lineLimit(1)
                    .foregroundColor(request ? palette.ink : palette.muted)
                    .padding(.horizontal, 8)
                    .padding(.top, 1)
                    .padding(.bottom, 0.5)
                    Spacer()
                    XauContactNumber(number: number)
                        .padding(.trailing, 8)
                        .padding(.vertical, 4)
                }
                .padding(.bottom, 2)
                if !thread.name.isEmpty {
                    Text(pendingTitle(thread))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                } else if thread.phase == .inviting {
                    Text(thread.inviteExpired ? "Convite expirado" : "A aguardar uma ligação")
                        .padding(.horizontal, 8)
                }
                Spacer(minLength: 0)
            }
            .padding(.top, 6)
        }
        .frame(minHeight: 76)
        .contentShape(Rectangle())
    }

    private func pendingTitle(_ thread: PairedSnapshot) -> LocalizedStringKey {
        switch thread.phase {
        case .consent: thread.contactRequest ? "Confirmar ligação" : "Pedido de contacto"
        case .joining: LocalizedStringKey(thread.joiningTitle)
        case .invalidated:
            switch (thread.contactDeleted, thread.revocationPending) {
            case (true, true?): "Contacto apagado · remoção pendente"
            case (true, _): "Contacto apagado"
            case (false, true?): "Cancelamento pendente"
            case (false, false?): "Convite cancelado"
            case (false, nil): "Convite inválido"
            }
        default: "Código QR privado"
        }
    }
}

struct XauXatEmptyState: View {
    let palette: XauXatPalette
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    var actionTitle: LocalizedStringKey = "Iniciar conversa"
    let action: (() -> Void)?

    var body: some View {
        VStack(spacing: 9) {
            Text(title)
                .font(.system(size: 18, weight: .bold, design: .default))
                .foregroundStyle(palette.ink)
            Text(subtitle)
                .font(.system(size: 14, weight: .regular, design: .default))
                .foregroundStyle(palette.muted)
                .multilineTextAlignment(.center)
            if let action {
                Button(action: action) {
                    Text(actionTitle)
                        .font(.system(size: 14, weight: .bold, design: .default))
                        .foregroundStyle(palette.ivoryInk)
                        .frame(maxWidth: 250, minHeight: 52)
                        .background(palette.ivory)
                        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                }
                .padding(.top, 18)
            }
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
