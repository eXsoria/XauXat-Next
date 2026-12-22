// Adaptado de XauXatHomeView.swift, eXsoria/XauXat 141caa446 (build 368).
// 2026-12-22 · Perfil local e conversa persistente do motor Next. Ver ios/NOTICE.md.
import SwiftUI

@main
struct XauXatNextApp: App {
    @StateObject private var profile = XauProfile()
    @StateObject private var directory = XauConversations()
    @AppStorage("XauXatTheme") private var theme: XauXatThemeMode = .system
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if let name = profile.name {
                    XauXatHomeView(name: name, profile: profile, directory: directory, theme: $theme)
                } else {
                    XauXatWelcomeView(profile: profile, access: directory.access)
                }
            }
            .preferredColorScheme(theme.scheme)
            .overlay { if phase != .active { Color(uiColor: .systemBackground).ignoresSafeArea() } }
            .onChange(of: phase) { phase in
                if phase == .background { directory.lock(); profile.lock() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
                directory.lock()
                profile.lock()
            }
        }
    }
}

private struct NewChatRoute: Identifiable {
    let chat: PairedConversation
    let scan: Bool
    let id = UUID()
}

private struct XauXatHomeView: View {
    let name: String
    @ObservedObject var profile: XauProfile
    @ObservedObject var directory: XauConversations
    @Binding var theme: XauXatThemeMode
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var phase
    @State private var tab: XauXatTab = .chats
    @State private var atCapacity = false
    @State private var route: NewChatRoute?
    @State private var query = ""
    private var palette: XauXatPalette { XauXatPalette(colorScheme) }

    var body: some View {
        NavigationView {
            XauXatBottomNavigation(palette: palette, selection: $tab, unreadCounts: (phase == .active ? directory.unreadCount : 0, 0)) { page in
                VStack(spacing: 0) {
                    XauXatHeader(
                        showsMask: page != .settings, palette: palette,
                        action: page == .settings ? nil : { add(scan: false) },
                        qrAction: page == .settings ? nil : { add(scan: true) }
                    )
                    .disabled(directory.restoring)
                    Text(page.title)
                        .accessibilityAddTraits(.isHeader)
                        .font(.system(size: 32, weight: .bold))
                        .foregroundStyle(palette.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 22)
                        .padding(.top, 4)
                        .padding(.bottom, 18)
                    content(page)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                }
                .background(palette.background.ignoresSafeArea())
            }
            .navigationBarHidden(true)
        }
        .navigationViewStyle(.stack)
        .tint(palette.ink)
        .sheet(item: $route) { target in
            XauNewChat(name: name, chat: target.chat, directory: directory, scan: target.scan)
                .task(id: phase) {
                    if phase == .active { await directory.prepare(target.chat, profile: profile) }
                }
        }
        .alert("Limite de conversas", isPresented: $atCapacity) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Esta versão permite até oito conversas ou convites em simultâneo. Podes cancelar um convite pendente para libertar espaço.")
        }
        .onChange(of: tab) { _ in query = "" }
        .task(id: phase) {
            if phase == .active { await directory.activate(profile) }
        }
    }

    private func add(scan: Bool) {
        guard route == nil, !directory.restoring else { return }
        guard let session = directory.available() else { atCapacity = true; return }
        route = NewChatRoute(chat: session, scan: scan)
    }

    @ViewBuilder private func content(_ page: XauXatTab) -> some View {
        switch page {
        case .settings:
            XauXatSettingsHome(name: name, directory: directory, theme: $theme) {
                directory.lock()
                profile.lock()
            }
        case .notes:
            XauXatVaultView()
        case .groups:
            Text("Sem grupos")
                .foregroundStyle(palette.muted).padding(.top, 30)
        case .chats, .contacts:
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "magnifyingglass").foregroundStyle(palette.muted)
                    TextField("Pesquisar", text: $query).autocorrectionDisabled()
                    if !query.isEmpty {
                        Button { query = "" } label: { Image(systemName: "xmark.circle.fill") }
                            .accessibilityLabel("Limpar")
                    }
                }
                .padding(12).background(palette.surface, in: Capsule())
                .padding(.horizontal, 22)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        let visible = entries(page)
                        ForEach(visible, id: \.subscriptionID) { chat in
                            row(chat, in: page)
                        }
                        if visible.isEmpty {
                            if directory.restoring {
                                ProgressView().padding()
                            } else {
                                Text(query.isEmpty ? (page == .contacts ? "Sem contactos" : "Sem conversas") : "Sem resultados")
                                    .foregroundStyle(palette.muted).padding(.top, 30)
                            }
                        }
                    }
                    .padding(.horizontal, 22)
                }
            }
        }
    }

    private func entries(_ page: XauXatTab) -> [PairedConversation] {
        let matches = directory.sessions.filter { chat in
            guard let item = chat.snapshot else {
                return query.isEmpty && [.missing, .unavailable, .uncertain].contains(chat.stage)
            }
            if item.phase != .active { return page == .chats && query.isEmpty }
            return query.isEmpty || item.name.localizedCaseInsensitiveContains(query)
        }
        guard page == .contacts else { return matches }
        return matches.sorted {
            ($0.snapshot?.name ?? "").localizedStandardCompare($1.snapshot?.name ?? "") == .orderedAscending
        }
    }

    @ViewBuilder private func row(_ chat: PairedConversation, in page: XauXatTab) -> some View {
        if let thread = chat.snapshot {
            if thread.phase == .active {
                NavigationLink { XauXatConversationView(chat: chat) } label: {
                    XauXatChatRow(localNumber: chat.localNumber, snapshot: thread,
                                  unread: page == .chats ? chat.unreadCount : 0)
                }
                .buttonStyle(.plain)
            } else {
                Button { route = NewChatRoute(chat: chat, scan: false) } label: {
                    HStack(spacing: 0) {
                        XauContactNumber(number: chat.localNumber)
                        XauXatSettingsRow(palette: palette, symbol: "qrcode", title: pendingTitle(thread.phase),
                                      value: thread.name.isEmpty ? nil : thread.name, showSeparator: false)
                    }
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

    private func pendingTitle(_ phase: PairedSnapshot.Phase) -> LocalizedStringKey {
        switch phase {
        case .consent: "Pedido de contacto"
        case .joining: "A aguardar confirmação"
        case .invalidated: "Convite inválido"
        default: "Código QR privado"
        }
    }
}
