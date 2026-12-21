// Adaptado de XauXatHomeView.swift, eXsoria/XauXat 141caa446 (build 368).
// 2026-12-21 · Dados sintéticos, pesquisa e navegação sem o motor original.
// Ver ios/README.md e LICENSE.reference.

import SwiftUI

@main
struct XauXatNextApp: App {
    @ObservedObject private var account = AccountSession.shared
    @State private var entered = false
    @State private var theme: XauXatThemeMode = .system

    var body: some Scene {
        WindowGroup {
            Group {
                if entered {
                    XauXatHomeView(theme: $theme, inbox: account.inbox(for: account.currentID))
                        .id(account.currentID)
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
    @State private var tab: XauXatTab = .chats
    @Binding var inbox: DemoInbox
    @State private var showNewChat = false
    @State private var showQRNotice = false

    private var palette: XauXatPalette { XauXatPalette(colorScheme) }

    var body: some View {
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
                            XauXatSettingsHome(palette: palette, theme: $theme)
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

    private var threads: [DemoThread] {
        let kind: DemoThread.Kind = page == .notes ? .vault : (page == .groups ? .group : .direct)
        let matches = inbox.matching(kind, search: search)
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
            ScrollView {
                LazyVStack(spacing: 0) {
                    if threads.isEmpty {
                        Text("Sem resultados").foregroundStyle(palette.muted).padding(.top, 30)
                    }
                    ForEach(threads) { thread in
                        NavigationLink {
                            ConversationDestination(id: thread.id, inbox: $inbox)
                                .id(thread.id)
                        } label: {
                            if thread.isVault {
                                vaultRow(thread)
                            } else {
                                XauXatChatRow(thread: thread, palette: palette, contactStyle: page == .contacts)
                            }
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("thread.\(thread.id)")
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
                .privacySensitive()
            Button {
                search = ""
                showSearch = false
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
            XauXatConversationView(thread: thread, messages: thread.messages) { text in
                inbox.append(text, to: id)
            }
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
