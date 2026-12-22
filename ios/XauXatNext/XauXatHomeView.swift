// Adaptado de XauXatHomeView.swift, eXsoria/XauXat 141caa446 (build 368).
// 2026-12-22 · Perfil local e conversa persistente do motor Next. Ver ios/NOTICE.md.
import SwiftUI

@main
struct XauXatNextApp: App {
    @StateObject private var profile = XauProfile()
    @StateObject private var chat = PairedConversation()
    @AppStorage("XauXatTheme") private var theme: XauXatThemeMode = .system
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            Group {
                if let name = profile.name {
                    XauXatHomeView(name: name, profile: profile, chat: chat, theme: $theme)
                } else {
                    XauXatWelcomeView(profile: profile, access: chat.access)
                }
            }
            .preferredColorScheme(theme.scheme)
            .overlay { if phase != .active { Color(uiColor: .systemBackground).ignoresSafeArea() } }
            .onChange(of: phase) { phase in
                if phase == .background { chat.lock(); profile.lock() }
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
                chat.lock()
                profile.lock()
            }
        }
    }
}

private enum NewChatRoute: Int, Identifiable {
    case menu, scan, pending
    var id: Int { rawValue }
}

private struct XauXatHomeView: View {
    let name: String
    @ObservedObject var profile: XauProfile
    @ObservedObject var chat: PairedConversation
    @Binding var theme: XauXatThemeMode
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var phase
    @State private var tab: XauXatTab = .chats
    @State private var route: NewChatRoute?
    @State private var query = ""
    private var palette: XauXatPalette { XauXatPalette(colorScheme) }

    var body: some View {
        NavigationView {
            XauXatBottomNavigation(palette: palette, selection: $tab, unreadCounts: (0, 0)) { page in
                VStack(spacing: 0) {
                    XauXatHeader(
                        showsMask: page != .settings, palette: palette,
                        action: page == .settings ? nil : { route = .menu },
                        qrAction: page == .settings ? nil : { route = .scan }
                    )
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
            XauNewChat(name: name, chat: chat, scan: target == .scan)
        }
        .onChange(of: tab) { _ in query = "" }
        .task(id: phase) {
            guard phase == .active, let access = chat.access, profile.isApproved(access) else { return }
            guard let slotID = profile.slotID else { return }
            chat.bind(to: slotID)
            if chat.stage == .permission {
                chat.ageConfirmed = true
                await chat.agree()
            } else if chat.stage == .locked {
                await chat.reopen()
            }
        }
    }

    @ViewBuilder private func content(_ page: XauXatTab) -> some View {
        switch page {
        case .settings:
            XauXatSettingsHome(name: name, chat: chat, theme: $theme) {
                chat.lock()
                profile.lock()
            }
        case .groups, .notes:
            Text(page == .groups ? "Sem grupos" : "Cofre vazio")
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
                    if let thread = chat.snapshot, thread.phase == .active {
                        if query.isEmpty || thread.name.localizedCaseInsensitiveContains(query) {
                            NavigationLink { XauXatConversationView(chat: chat) } label: {
                                XauXatChatRow(snapshot: thread)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Text("Sem resultados").foregroundStyle(palette.muted).padding(.top, 30)
                        }
                    } else if chat.snapshot != nil {
                        Button { route = .pending } label: {
                            XauXatSettingsRow(palette: palette, symbol: "qrcode", title: pendingTitle, showSeparator: false)
                        }.padding(.horizontal, 22)
                    } else if [.missing, .unavailable, .uncertain].contains(chat.stage) {
                        XauConnectionStatus(chat: chat).padding()
                    } else if chat.stage == .opening {
                        ProgressView().padding()
                    } else {
                        Text(page == .contacts ? "Sem contactos" : "Sem conversas")
                            .foregroundStyle(palette.muted).padding(.top, 30)
                    }
                }
            }
        }
    }

    private var pendingTitle: LocalizedStringKey {
        switch chat.snapshot?.phase {
        case .consent: "Pedido de contacto"
        case .joining: "A aguardar confirmação"
        case .invalidated: "Convite inválido"
        default: "Código QR privado"
        }
    }
}
