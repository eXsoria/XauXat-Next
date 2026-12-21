// Adaptado de XauXatHomeView.swift, eXsoria/XauXat 141caa446 (build 368).
// 2026-12-21 · Dados sintéticos, pesquisa e navegação sem o motor original.
// Ver ios/README.md e LICENSE.reference.

import SwiftUI

@main
struct XauXatNextApp: App {
    @State private var entered = false
    @State private var theme: XauXatThemeMode = .system

    var body: some Scene {
        WindowGroup {
            Group {
                if entered {
                    XauXatHomeView(theme: $theme)
                } else {
                    XauXatWelcomeView { entered = true }
                }
            }
            .preferredColorScheme(theme.scheme)
        }
    }
}

struct XauXatHomeView: View {
    @Binding var theme: XauXatThemeMode
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var phase
    @State private var locked = false
    @State private var decoy = false
    @State private var generation = UUID()
    @State private var tab: XauXatTab = .chats
    @State private var inbox = DemoInbox()
    @State private var showNewChat = false
    @State private var showQRNotice = false

    private var palette: XauXatPalette { XauXatPalette(colorScheme) }

    var body: some View {
        Group {
            if locked {
                DemoPIN(access: $inbox.access, scope: .app, title: "XauXat", lockScreen: true, special: { result in
                    if result == .duress { inbox = DemoInbox() }
                    decoy = result == .decoy
                    locked = false
                }) {
                    locked = false
                }
            } else if decoy {
                VStack(spacing: 24) {
                    XauXatMask(accent: palette.ivory, eyeColor: palette.ink)
                    Text("Sem conversas").font(.title2)
                    Button("Trancar") { decoy = false; locked = true }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(palette.background.ignoresSafeArea())
            } else {
                navigation.id(generation)
            }
        }
        .onChange(of: phase) { phase in
            if phase == .background {
                generation = UUID()
                showNewChat = false
                showQRNotice = false
                decoy = false
                locked = inbox.access.has(.app)
            }
        }
    }

    private var navigation: some View {
        NavigationView {
            XauXatBottomNavigation(
                palette: palette, selection: $tab,
                unreadCounts: (inbox.unread(.direct), inbox.unread(.group))
            ) { page in
                VStack(spacing: 0) {
                    XauXatHeader(
                        showsMask: page != .settings,
                        palette: palette,
                        action: page == .settings ? nil : { showNewChat = true },
                        qrAction: page == .settings ? nil : { showQRNotice = true }
                    )
                    Group {
                        if page == .settings {
                            XauXatSettingsHome(palette: palette, theme: $theme, inbox: $inbox)
                        } else {
                            XauXatThreadList(page: page, palette: palette, inbox: $inbox)
                                .id(page)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .background(palette.background.ignoresSafeArea())
            }
            .navigationBarHidden(true)
        }
        .navigationViewStyle(.stack)
        .tint(palette.ink)
        .sheet(isPresented: $showNewChat) {
            XauXatNewChatSheet(palette: palette)
        }
        .alert("Leitor de QR indisponível", isPresented: $showQRNotice) {
            Button("Fechar", role: .cancel) {}
        } message: {
            Text("Esta demonstração não liga novos contactos nem acede à câmara.")
        }
    }
}

private struct XauXatThreadList: View {
    let page: XauXatTab
    let palette: XauXatPalette
    @Binding var inbox: DemoInbox
    @State private var search = ""
    @State private var showSearch = false
    @State private var revealArchive = false
    @State private var selection: Set<String>?
    @State private var pending: Set<String> = []
    @State private var removingContacts = false
    @State private var revealed: String?
    @State private var destination: String?
    @State private var options: DemoThread?
    @State private var queuedAction: ThreadAction?
    @State private var pin: Challenge?
    @State private var nextChallenge: Challenge?
    @State private var notice = ""

    private struct Challenge: Identifiable {
        let id = UUID()
        let scope: DemoAccess.Scope
        let title: String
        let success: () -> Void
    }

    private var threads: [DemoThread] {
        let kind: DemoThread.Kind = page == .notes ? .vault : (page == .groups ? .group : .direct)
        if revealArchive && page == .groups {
            return inbox.threads.filter { $0.isArchived && $0.isGroup }
        }
        let matches = inbox.matching(kind, search: search)
            .filter { page == .contacts || !$0.cleared }
            .sorted { $0.isFavorite && !$1.isFavorite }
        if page == .contacts {
            return matches.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        }
        return matches
    }

    var body: some View {
        VStack(spacing: 0) {
            Text(page.title)
                .accessibilityAddTraits(.isHeader)
                .font(.system(size: 32, weight: .bold))
                .foregroundStyle(palette.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 22)
                .padding(.top, 4)
                .padding(.bottom, showSearch || page == .notes ? 18 : 6)
            if showSearch { searchBar }
            if selection != nil { selectionBar }
            if !notice.isEmpty {
                Text(notice).font(.footnote).foregroundStyle(palette.danger)
            }
            ScrollView {
                LazyVStack(spacing: 0) {
                    if threads.isEmpty {
                        Text("Sem resultados").foregroundStyle(palette.muted).padding(.top, 30)
                    }
                    ForEach(threads) { thread in
                        if thread.isVault {
                            NavigationLink {
                                ConversationDestination(id: thread.id, inbox: $inbox).id(thread.id)
                            } label: { vaultRow(thread) }
                            .buttonStyle(.plain)
                            .accessibilityIdentifier("thread.\(thread.id)")
                        } else if selection != nil {
                            Button {
                                if selection?.remove(thread.id) == nil { selection?.insert(thread.id) }
                            } label: {
                                HStack {
                                    Image(systemName: selection?.contains(thread.id) == true ? "checkmark.circle.fill" : "circle")
                                    XauXatChatRow(thread: thread, palette: palette, contactStyle: page == .contacts)
                                }
                            }.buttonStyle(.plain).disabled(thread.isLocked)
                        } else {
                            SwipeThread(thread: thread, palette: palette, contacts: page == .contacts, revealed: $revealed) {
                                perform($0, on: thread)
                            }
                        }
                    }
                    if page == .notes {
                        Label("Adicionar cofre", systemImage: "plus.circle")
                            .font(.headline)
                            .foregroundStyle(palette.muted)
                            .padding(.vertical, 16)
                            .accessibilityHint("Indisponível na demonstração")
                    }
                }
                .padding(.horizontal, 22)
                .background(GeometryReader { proxy in
                    Color.clear.preference(key: PullOffset.self, value: proxy.frame(in: .named("threads")).minY)
                })
            }
            .coordinateSpace(name: "threads")
            .onPreferenceChange(PullOffset.self) { offset in
                if page != .notes && offset > 48 && !showSearch { showSearch = true }
            }
            .modifier(SearchAction(enabled: page != .notes, showSearch: $showSearch))
            .onChange(of: threads.map(\.id)) { ids in selection?.formIntersection(ids) }
        }
        .background(
            NavigationLink(isActive: Binding(get: { destination != nil }, set: { if !$0 { destination = nil } })) {
                if let id = destination { ConversationDestination(id: id, inbox: $inbox).id(id) }
            } label: { EmptyView() }
        )
        .sheet(item: $options, onDismiss: runQueued) { item in
            ThreadOptions(thread: item, palette: palette) { command in
                queuedAction = command
                actionTarget = item.id
                options = nil
            }
        }
        .sheet(item: $pin, onDismiss: {
            if let next = nextChallenge {
                nextChallenge = nil
                pin = next
            }
        }) { challenge in
            DemoPIN(access: $inbox.access, scope: challenge.scope, title: challenge.title, complete: challenge.success)
        }
        .alert(removingContacts ? "Apagar contactos?" : "Apagar as mensagens selecionadas?", isPresented: $confirming) {
            Button("Apagar", role: .destructive) { confirmDeletion() }
            Button("Cancelar", role: .cancel) { pending = [] }
        } message: {
            Text("Esta ação afeta apenas os exemplos deste perfil.")
        }
        .onDisappear { reset() }
    }

    @State private var actionTarget: String?
    @State private var confirming = false

    private func reset() {
        search = ""
        showSearch = false
        revealArchive = false
        notice = ""
        revealed = nil
        selection = nil
        pending = []
    }

    private func runQueued() {
        defer { actionTarget = nil; queuedAction = nil }
        guard let command = queuedAction, let target = actionTarget,
              let thread = threads.first(where: { $0.id == target }) else { return }
        perform(command, on: thread)
    }

    private var selectionBar: some View {
        HStack {
            Button("Cancelar") { selection = nil }
            Spacer()
            Button("Selecionar tudo") { selection = Set(threads.filter { !$0.isLocked }.map(\.id)) }
            Spacer()
            Button(role: .destructive) {
                pending = selection ?? []
                removingContacts = page == .contacts
                confirming = !pending.isEmpty
            } label: {
                Label("Apagar (\(selection?.count ?? 0))", systemImage: "trash")
            }.disabled(selection?.isEmpty != false)
        }
        .font(.subheadline)
        .padding(.horizontal, 22)
        .frame(minHeight: 44)
    }

    private func perform(_ action: ThreadAction, on thread: DemoThread) {
        revealed = nil
        notice = ""
        let id = thread.id
        guard let i = inbox.threads.firstIndex(where: { $0.id == id }) else { return }
        switch action {
        case .more: options = thread
        case .select: selection = thread.isLocked ? [] : [id]
        case .mute: inbox.threads[i].isMuted.toggle()
        case .favorite: inbox.threads[i].isFavorite.toggle()
        case .archive:
            pin = Challenge(scope: .archive, title: thread.isArchived ? "Mostrar conversa" : "Arquivar") {
                if let index = inbox.threads.firstIndex(where: { $0.id == id }) {
                    inbox.threads[index].isArchived.toggle()
                }
            }
        case .lock:
            pin = Challenge(scope: .thread(id), title: thread.isLocked ? "Destrancar" : "Trancar") {
                guard let index = inbox.threads.firstIndex(where: { $0.id == id }) else { return }
                if inbox.threads[index].isLocked { inbox.access.remove(.thread(id)) }
                inbox.threads[index].isLocked.toggle()
            }
        case .open:
            if thread.isLocked {
                pin = Challenge(scope: .thread(id), title: "Abrir conversa") { destination = id }
            } else { destination = id }
        case .delete, .remove:
            pending = [id]
            removingContacts = action == .remove
            confirming = true
        }
    }

    private func confirmDeletion() {
        let targets = threads.filter { pending.contains($0.id) }
        guard targets.count == pending.count else { return }
        guard inbox.access.has(.app) else {
            pending = []
            selection = nil
            notice = "Configura um PIN em Definições → Privacidade e segurança → Bloqueio da aplicação antes de apagar."
            return
        }
        let ids = pending
        let remove = removingContacts
        let apply: () -> Void = {
            inbox.delete(ids: ids, removeContacts: remove)
            selection = nil
            pending = []
        }
        let owner = Challenge(scope: .app, title: "Confirmar eliminação", success: apply)
        if let locked = targets.first(where: { $0.isLocked }) {
            guard targets.count == 1, inbox.access.has(.thread(locked.id)) else { return }
            pin = Challenge(scope: .thread(locked.id), title: "Destrancar") { nextChallenge = owner }
        } else { pin = owner }
    }

    private func searchArchive() {
        guard page == .groups, !inbox.access.linkedArchive, inbox.access.has(.archive),
              DemoAccess.valid(search) else { return }
        let result = inbox.access.check(search, for: .archive)
        search = ""
        switch result {
        case .ok: revealArchive = true
        case .suspended: notice = "Acesso temporariamente bloqueado."
        default: notice = "Sem resultados."
        }
    }

    private struct SearchAction: ViewModifier {
        let enabled: Bool
        @Binding var showSearch: Bool

        @ViewBuilder func body(content: Content) -> some View {
            if enabled {
                content.accessibilityAction(named: Text("Pesquisar")) { showSearch = true }
            } else {
                content
            }
        }
    }

    private struct PullOffset: PreferenceKey {
        static let defaultValue: CGFloat = 0
        static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(palette.muted)
            TextField("Pesquisar", text: $search)
                .foregroundStyle(palette.ink)
                .disableAutocorrection(true)
                .submitLabel(.search)
                .onSubmit(searchArchive)
                .onChange(of: search) { if !$0.isEmpty { revealArchive = false; notice = "" } }
                .privacySensitive()
            if page == .groups && inbox.access.linkedArchive {
                Button {
                    pin = Challenge(scope: .archive, title: "Grupos arquivados") {
                        search = ""
                        revealArchive = true
                    }
                } label: { Image(systemName: "archivebox") }
                .accessibilityLabel("Grupos arquivados")
                .accessibilityIdentifier("xauxat.search.archive")
            }
            Button {
                reset()
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(palette.muted)
            }
            .accessibilityLabel("Fechar pesquisa")
        }
        .font(.system(size: 15))
        .padding(.horizontal, 14)
        .frame(height: 40)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 22)
        .padding(.bottom, 12)
    }

    private func vaultRow(_ thread: DemoThread) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "lock.square.fill")
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(palette.ivoryInk)
                .frame(width: 50, height: 50)
                .background(palette.ivory, in: Circle())
            VStack(alignment: .leading, spacing: 5) {
                Text(thread.name).font(.headline).foregroundStyle(palette.ink)
                Text("Notas de exemplo. Sem proteção ou gravação.")
                    .font(.subheadline).foregroundStyle(palette.muted)
            }
            Spacer()
        }
        .padding(.vertical, 12)
        .contentShape(Rectangle())
    }
}

private struct ConversationDestination: View {
    let id: String
    @Binding var inbox: DemoInbox

    var body: some View {
        if let thread = inbox.threads.first(where: { $0.id == id }) {
            XauXatConversationView(initialThread: thread, inbox: $inbox)
            .onAppear { inbox.markRead(id) }
        }
    }
}

private struct XauXatNewChatSheet: View {
    let palette: XauXatPalette
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationView {
            ScrollView {
                XauXatSettingsCard(palette: palette) {
                    XauXatSettingsRow(palette: palette, symbol: "bubble.left", title: "Nova conversa", value: "Conversa privada")
                    XauXatSettingsRow(palette: palette, symbol: "person.3", title: "Criar grupo", value: "Convidar membros")
                    XauXatSettingsRow(palette: palette, symbol: "qrcode", title: "Criar código QR privado")
                    XauXatSettingsRow(palette: palette, symbol: "qrcode.viewfinder", title: "Ler código QR", showSeparator: false)
                }
                .disabled(true)
                Text("A criação de ligações está indisponível nesta demonstração.")
                    .font(.footnote).foregroundStyle(palette.muted).padding(.top, 12)
            }
            .padding(.horizontal, 22)
            .background(palette.background.ignoresSafeArea())
            .navigationTitle("Nova conversa")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Fechar")
                }
            }
        }
        .navigationViewStyle(.stack)
        .tint(palette.ink)
    }
}
