// UI from eXsoria/XauXat 8d263036, LocalAuth/ConversationAccess.swift and PasscodeView.swift. AGPL-3.0, see ios/NOTICE.md.
// Visual and interaction reference: XauXat 0.0.1 ConversationAccess.swift
// at b69f3e3b. The PIN policy and history permissions belong to Next.
import SwiftUI

@MainActor
struct XauProtectionSheet<Content: View>: View {
    let action: XauProtectionAction
    @ViewBuilder let content: () -> Content
    @ObservedObject var plus = XauXatPlusEntitlements.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if action.allowed(by: plus.access) {
            content()
        } else {
            NavigationView {
                XauXatPlusView(plus: plus)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Fechar") { dismiss() } }
                    }
            }
            .navigationViewStyle(.stack)
        }
    }
}

extension View {
    @MainActor
    func xauLockCover(chat: PairedConversation, request: Binding<ConversationLock.Request?>) -> some View {
        sheet(item: request) { request in
            XauProtectionSheet(action: .lock(creating: request.action == .setup)) {
                XauConversationLock(chat: chat, request: request)
            }
        }
    }
}

@MainActor
protocol XauLockAuthority: ObservableObject {
    var lockUnavailable: Bool { get }
    func current(_ request: ConversationLock.Request) -> Bool
    func applyLock(_ request: ConversationLock.Request, with credential: ConversationLock.Credential) async throws
    func staysOpen(after request: ConversationLock.Request) -> Bool
}

extension PairedConversation: XauLockAuthority {
    var lockUnavailable: Bool { stage != .ready }
    func staysOpen(after request: ConversationLock.Request) -> Bool {
        if case .open = request.action { return true }
        return false
    }
}

@MainActor
struct XauConversationLock<Authority: XauLockAuthority>: View {
    @ObservedObject var chat: Authority
    let request: ConversationLock.Request
    let sharedVault: Bool
    let linkedArchivePIN: Bool
    @EnvironmentObject private var profile: XauProfile
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene

    private enum Step: Equatable { case choose, app, authorizeNew, create, confirm, separate }
    @State private var step: Step
    @State private var pin = ""
    @State private var first = ""
    @State private var owner: XauProfile.ConversationOwner?
    @State private var status = PINStatus.ready
    @State private var errorText: String?
    @State private var work: Task<Void, Never>?
    @State private var unavailable = false

    init(chat: Authority, request: ConversationLock.Request, sharedVault: Bool = false,
         linkedArchivePIN: Bool = false) {
        self.chat = chat
        self.request = request
        self.sharedVault = sharedVault
        self.linkedArchivePIN = linkedArchivePIN
        let initial: Step = request.action == .setup ? .choose :
            (request.expected?.method == .appPIN ? .app : .separate)
        _step = State(initialValue: initial)
    }

    private var palette: XauXatPalette { XauXatPalette(scheme) }
    private var active: Bool { scene == .active && chat.current(request) }
    private var waiting: Bool { work != nil || profile.busy }
    private var pinStatus: PINStatus {
        switch step {
        case .app, .authorizeNew: return profile.pinStatus
        case .separate: return status
        default: return .ready
        }
    }
    private var canSubmit: Bool { active && pin.count == 6 && !waiting && !pinStatus.blocked }
    private var title: LocalizedStringKey {
        if sharedVault {
            switch step {
            case .choose: return "Proteger cofre partilhado"
            case .app, .authorizeNew: return "Introduz o PIN da app"
            case .create: return "Define o PIN deste cofre"
            case .confirm: return "Confirma o PIN deste cofre"
            case .separate: return "Introduz o PIN deste cofre"
            }
        }
        if request.scope.archive {
            switch step {
            case .choose: return "PIN dos grupos arquivados"
            case .app, .authorizeNew: return "Introduz o PIN da app"
            case .create: return "Novo PIN dos grupos arquivados"
            case .confirm: return "Confirma o PIN dos grupos arquivados"
            case .separate: return "Introduz o PIN dos grupos arquivados"
            }
        }
        switch step {
        case .choose: return "Trancar conversa"
        case .app, .authorizeNew: return "Introduz o PIN da app"
        case .create: return "Define o PIN desta conversa"
        case .confirm: return "Confirma o PIN desta conversa"
        case .separate: return "Conversa trancada"
        }
    }

    var body: some View {
        ZStack {
            palette.background.ignoresSafeArea()
            if active {
                if step == .choose {
                    XauXatSettingsOptionsPage(title: title, close: { dismiss() }) {
                        choices
                    }
                } else {
                    challenge
                }
            }
        }
        .interactiveDismissDisabled(waiting)
        .privacySensitive()
        .xauUnavailable($unavailable)
        .onChange(of: scene) { if $0 != .active { interrupt() } }
        .onChange(of: chat.lockUnavailable) { if $0 { interrupt() } }
        .onDisappear(perform: clear)
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: 0) {
            XauXatSectionTitle(sharedVault ? "Como queres abrir este cofre?" :
                    (request.scope.archive ? "Como queres abrir os grupos arquivados?" : "Como queres destrancar esta conversa?"),
                               palette: palette)
            if sharedVault {
                Text("Este PIN só se aplica neste dispositivo. Cada membro escolhe o seu.")
                    .font(.footnote).foregroundStyle(palette.muted)
                    .padding(.bottom, 8)
            }
            XauXatSettingsCard(palette: palette) {
                Button { step = .app } label: {
                    XauXatSettingsRow(palette: palette, symbol: "lock",
                                      title: "Usar o mesmo PIN de desbloqueio do XauXat", selected: linkedArchivePIN)
                }
                .disabled(linkedArchivePIN)
                .accessibilityIdentifier(request.scope.archive ? "xauxat.archive.useAppPIN" : "thread.lock.app")
                if !request.scope.archive {
                    Button { unavailable = true } label: {
                        XauXatSettingsRow(palette: palette, symbol: "faceid", title: "Usar Face ID")
                    }
                }
                Button { step = .authorizeNew } label: {
                    XauXatSettingsRow(palette: palette, symbol: "number", title: "Definir um PIN manualmente",
                                      showSeparator: false)
                }
                .accessibilityIdentifier(request.scope.archive ? "xauxat.archive.manualPIN" : "thread.lock.separate")
            }
            .buttonStyle(.plain)
            if request.scope.archive {
                XauXatSettingsFooter {
                    Text("O mesmo PIN protege todos os grupos arquivados neste perfil. Após três erros, tens de esperar uma hora.")
                    Text("Para os consultar, toca no arquivo junto à pesquisa de Grupos e confirma o PIN. Os grupos arquivados ficam fora da pesquisa normal e dos contadores.")
                }
            }
        }
    }

    private var reason: String {
        if let message = errorText ?? pinStatus.message { return message }
        if step == .create || step == .confirm {
            return "Escolhe um PIN próprio de 6 dígitos. Se o esqueceres, não o podes recuperar."
        }
        if sharedVault { return "Autentica-te para aceder a este cofre partilhado." }
        if request.scope.archive { return "Autentica-te para aceder aos grupos arquivados." }
        if request.action == .remove { return "Confirma o PIN para remover a proteção desta conversa." }
        if request.action == .setup { return "Autentica-te para proteger esta conversa." }
        return "Autentica-te para abrir esta conversa."
    }

    private var challenge: some View {
        PasscodeView(passcode: $pin, reason: reason,
                     buttonsEnabled: !waiting && !pinStatus.blocked,
                     title: title, onCancel: { dismiss() })
            .accessibilityIdentifier("thread.lock.pin")
            .overlay(alignment: .topLeading) {
                if pinStatus.blocked && !waiting {
                    XauXatSettingsBackButton { dismiss() }
                }
            }
            .onChange(of: pin) { value in
                if !value.isEmpty { errorText = nil }
                if value.count == 6 { submit() }
            }
            .onChange(of: pinStatus.blocked) { blocked in
                if blocked { pin = "" }
            }
            .task(id: waiting) { if !waiting { await watchAttempts() } }
    }

    private func watchAttempts() async {
        if step == .app || step == .authorizeNew {
            await profile.watchPIN()
        } else if step == .separate {
            do {
                while active && !Task.isCancelled {
                    let (current, delay) = try await ConversationLockStore.shared.status(request)
                    guard !Task.isCancelled, active else { return }
                    status = current
                    guard let delay else { return }
                    while active && !Task.isCancelled {
                        let time = delay.remaining(at: .now)
                        if time <= 0 { break }
                        status = .waiting(Int(ceil(time)))
                        try await Task.sleep(nanoseconds: 1_000_000_000)
                    }
                }
            } catch {
                if !Task.isCancelled { errorText = "Autenticação indisponível." }
            }
        }
    }

    private func submit() {
        guard canSubmit else { return }
        let candidate = pin
        pin = ""
        errorText = nil
        work = Task {
            defer { work = nil }
            do {
                let credential: ConversationLock.Credential
                switch step {
                case .choose: return
                case .app, .authorizeNew:
                    let verified = try await profile.verifyOwner(candidate, for: request)
                    guard active, !Task.isCancelled else { return }
                    if step == .authorizeNew {
                        owner = verified
                        step = .create
                        return
                    }
                    credential = .app(verified)
                case .create:
                    first = candidate
                    step = .confirm
                    return
                case .confirm:
                    guard let owner else { throw ConversationLock.Issue.unavailable }
                    let matched = first == candidate
                    first = ""
                    guard matched else {
                        errorText = "Os PINs não coincidem."
                        step = .create
                        return
                    }
                    credential = .setPIN(owner, candidate)
                case .separate:
                    credential = .separate(candidate)
                }
                try await chat.applyLock(request, with: credential)
                if chat.staysOpen(after: request) { return }
                dismiss()
            } catch ConversationLock.Issue.samePIN {
                step = .create
                errorText = "Escolhe um PIN diferente do PIN da aplicação."
            } catch ConversationLock.Issue.denied(let failure) {
                if step == .separate { status = failure }
            } catch {
                if step == .confirm { step = .create }
                errorText = "Não foi possível verificar a proteção. Tenta novamente."
            }
        }
    }

    private func interrupt() {
        clear()
        if chat.staysOpen(after: request) { return }
        dismiss()
    }

    private func clear() {
        work?.cancel()
        work = nil
        pin = ""
        first = ""
        owner = nil
        errorText = nil
    }
}
