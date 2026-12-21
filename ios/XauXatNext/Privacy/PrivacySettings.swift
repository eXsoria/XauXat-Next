// XauXat 141caa446 · XauXatHomeView e ConversationAccess. 21-12-2026.
// Opções e desafios locais no perfil sintético. Ver LICENSE.reference.
import SwiftUI

struct XauXatPrivacyView: View {
    @Binding var inbox: DemoInbox
    @ObservedObject private var account = AccountSession.shared
    @Environment(\.colorScheme) private var colorScheme
    @State private var flow: Choice?
    @State private var showArchive = false

    private enum Choice: String, Identifiable {
        case app = "PIN da aplicação"
        case archived = "Conversas arquivadas"
        case archivePIN = "PIN dos grupos arquivados"
        case decoy = "PIN alternativo"
        case duress = "PIN de coação"
        case disable = "Desativar bloqueio"
        var id: String { rawValue }
        var scope: DemoAccess.Scope {
            switch self {
            case .app, .disable: return .app
            case .archived, .archivePIN: return .archive
            case .decoy: return .decoy
            case .duress: return .duress
            }
        }
    }

    private var palette: XauXatPalette { XauXatPalette(colorScheme) }

    var body: some View {
        XauXatSettingsPage(spacing: 0) {
            XauXatSectionTitle("DISPOSITIVO", palette: palette)
            XauXatSettingsCard(palette: palette) {
                if !account.alternate {
                    row(.app, "lock", inbox.access.has(.app) ? "Alterar PIN da aplicação" : "Bloqueio da aplicação")
                }
                row(.archived, "archivebox", "Conversas arquivadas")
                    .disabled(!inbox.access.has(.archive))
                row(.archivePIN, "number", "PIN dos grupos arquivados")
                    .accessibilityIdentifier("xauxat.settings.archivePIN")
                if inbox.access.has(.app) && !account.alternate {
                    row(.decoy, "person.crop.circle", "PIN alternativo")
                    row(.duress, "exclamationmark.triangle", "PIN de coação")
                        .disabled(!inbox.access.has(.decoy))
                    row(.disable, "lock.open", "Desativar bloqueio")
                        .disabled(account.linkedArchiveExists)
                }
                NavigationLink { AccountIdentities(managing: true) } label: {
                    XauXatSettingsRow(palette: palette, symbol: "person.crop.circle.badge.checkmark", title: "Perfis protegidos")
                }
                XauXatSettingsRow(palette: palette, symbol: "faceid", title: "Biometria", value: "Indisponível", showSeparator: false)
                    .disabled(true)
            }
            XauXatSettingsFooter {
                Text("Demonstração em memória. Não uses um PIN real.")
                if !account.alternate {
                    Text("O PIN alternativo abre um ambiente separado. O PIN de coação substitui todos os perfis principais pelos desse ambiente e passa a ser o novo PIN da aplicação.")
                }
                Text("Para ver os grupos arquivados, introduz o PIN dos grupos na pesquisa. Se usares o PIN da aplicação, toca no arquivo junto à pesquisa.")
            }
            if account.linkedArchiveExists {
                Text("Define um PIN de arquivo separado em cada identidade antes de desativar o bloqueio.")
                    .font(.footnote).foregroundStyle(palette.muted)
            }
            NavigationLink(isActive: $showArchive) {
                ArchiveManager(inbox: $inbox)
            } label: { EmptyView() }
        }
        .buttonStyle(.plain)
        .navigationBarHidden(false)
        .navigationTitle("Privacidade e segurança")
        .sheet(item: $flow) { choice in
            DemoPIN(access: $inbox.access, scope: choice.scope, title: choice.rawValue,
                    change: choice != .archived && choice != .disable) {
                if choice == .archived { showArchive = true }
                if choice == .disable {
                    inbox.access.remove(.app)
                    inbox.access.remove(.duress)
                    inbox.access.remove(.decoy)
                }
            }
        }
    }

    private func row(_ choice: Choice, _ icon: String, _ title: LocalizedStringKey) -> some View {
        Button { flow = choice } label: {
            XauXatSettingsRow(palette: palette, symbol: icon, title: title)
        }
    }
}

private struct ArchiveManager: View {
    @Binding var inbox: DemoInbox
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let palette = XauXatPalette(scheme)
        let archived = inbox.threads.filter(\.isArchived)
        XauXatSettingsPage {
            if archived.isEmpty { Text("Sem conversas arquivadas").foregroundStyle(palette.muted) }
            ForEach(archived) { thread in
                Button {
                    if let index = inbox.threads.firstIndex(where: { $0.id == thread.id }) {
                        inbox.threads[index].isArchived = false
                    }
                } label: {
                    HStack {
                        Text(thread.name).foregroundStyle(palette.ink)
                        Spacer()
                        Label("Mostrar", systemImage: "tray.and.arrow.up")
                    }
                }
                .accessibilityIdentifier("show.\(thread.id)")
            }
        }
        .onChange(of: phase) { if $0 == .background { dismiss() } }
        .navigationTitle("Conversas arquivadas")
    }
}
