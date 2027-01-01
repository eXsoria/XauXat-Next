// eXsoria/XauXat 8d263036 · XauXatHomeView.swift · AGPL-3.0
// Adapted for local Next notes from VaultPINView and XauXatHomeView,
// eXsoria/XauXat 370 (b69f3e3b). See ios/NOTICE.md and LICENSE.reference.
import SwiftUI

extension PersonalVault.Tint {
    var color: Color {
        switch self {
        case .blue: return .blue
        case .green: return .green
        case .orange: return .orange
        case .purple: return .purple
        case .pink: return .pink
        case .teal: return .teal
        }
    }

    var label: LocalizedStringKey {
        switch self {
        case .blue: return "Azul"
        case .green: return "Verde"
        case .orange: return "Laranja"
        case .purple: return "Roxo"
        case .pink: return "Rosa"
        case .teal: return "Verde-azulado"
        }
    }
}

@MainActor
struct PersonalVaultView: View {
    private enum Step: Equatable { case choose, app, unlock, create, confirm, edit, notes, clear }
    let request: VaultRequest
    @ObservedObject var profile: XauProfile
    let batch: PersonalVault.Selection?
    let approved: (@MainActor (PersonalVault.ClearAuthorization) -> Void)?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    @Environment(\.dismiss) private var dismiss
    @State private var step: Step
    @State private var method: PersonalVault.Lock = .separate
    @State private var pin = ""
    @State private var first = ""
    @State private var session: PersonalVault.Session?
    @State private var proof: PersonalVault.LockAuthorization?
    @State private var authority: XauProfile.VaultAuthority?
    @State private var title = ""
    @State private var tint: PersonalVault.Tint?
    @State private var working = false
    @State private var unavailable = false
    @State private var feedback: String?
    @State private var separateStatus = PINStatus.ready
    @State private var updated = false
    @FocusState private var focused: Bool

    init(request: VaultRequest, profile: XauProfile, batch: PersonalVault.Selection? = nil,
         approved: (@MainActor (PersonalVault.ClearAuthorization) -> Void)? = nil) {
        self.request = request
        self.profile = profile
        self.batch = batch
        self.approved = approved
        if case .protection(.use(let target)) = request.action {
            _method = State(initialValue: target)
            _step = State(initialValue: request.header == nil ? .app : .unlock)
        } else {
            _step = State(initialValue: request.header == nil ? .choose : .unlock)
        }
    }

    private var palette: XauXatPalette { XauXatPalette(scheme) }
    private var current: Bool {
        phase == .active && UIApplication.shared.applicationState == .active &&
            UIApplication.shared.isProtectedDataAvailable && profile.slotID == request.scope.owner &&
            (try? request.scope.check()) != nil
    }
    private var pinStatus: PINStatus {
        switch step {
        case .app: return profile.pinStatus
        case .unlock: return request.header?.method == .app ? profile.pinStatus : separateStatus
        default: return .ready
        }
    }
    private var prompt: LocalizedStringKey {
        switch step {
        case .choose: return "Como queres proteger o cofre?"
        case .app: return "Introduz o PIN da aplicação"
        case .unlock: return request.header?.method == .app ? "Introduz o PIN da aplicação" : "Introduz o PIN do cofre"
        case .create: return "Novo PIN do cofre"
        case .confirm: return "Confirma o PIN do cofre"
        case .edit: return "Editar cofre"
        case .notes: return "Cofre"
        case .clear: return "Limpar cofre"
        }
    }

    var body: some View {
        NavigationView {
            ZStack {
                palette.background.ignoresSafeArea()
                if current {
                    if session != nil, step == .notes {
                        VaultTimeline(session: $session, profile: profile)
                    } else if let session, step == .clear {
                        clearConfirmation(session)
                    } else if step == .edit {
                        editor
                    } else {
                        challenge
                    }
                }
            }
            .navigationTitle(Text(verbatim: step == .edit ? "Editar cofre" : (session?.header.title ?? request.header?.title ?? "Cofre")))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button { close() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Fechar")
                        .accessibilityIdentifier("vault.close")
                }
            }
        }
        .navigationViewStyle(.stack)
        .interactiveDismissDisabled(working)
        .privacySensitive()
        .tint(palette.ink)
        .xauUnavailable($unavailable)
        .alert("Bloqueio do cofre atualizado", isPresented: $updated) { Button("OK") { close() } }
        .onChange(of: phase) { if $0 != .active { close() } }
        .onChange(of: profile.slotID) { _ in close() }
        // The parent owns the one-shot scope until all selected vaults
        // have been verified. Leaving the parent always revokes it.
        .onDisappear { clear(revoke: batch == nil) }
    }

    private func clearConfirmation(_ current: PersonalVault.Session) -> some View {
        VStack(spacing: 18) {
            Image(systemName: "trash").font(.largeTitle).foregroundStyle(palette.danger)
            if current.document.notes.isEmpty {
                Text("O cofre está vazio.").font(.headline)
            } else {
                Text("Apagar todo o conteúdo de «\(current.header.title)»?").font(.title2.bold())
                Text("As notas e os ficheiros deste cofre serão apagados definitivamente. O cofre e o PIN serão mantidos.")
                Button("Apagar conteúdo", role: .destructive, action: submit)
                    .accessibilityIdentifier("vault.clear.confirm")
            }
            Button("Fechar", role: .cancel, action: close)
            if let feedback { Text(verbatim: feedback).foregroundStyle(palette.danger) }
            if working { ProgressView() }
        }
        .multilineTextAlignment(.center)
        .disabled(working)
        .padding(22)
    }

    private var challenge: some View {
        ScrollView {
            VStack(spacing: 20) {
                Image(systemName: "lock.fill").font(.largeTitle).padding(.top, 30)
                Text(prompt).font(.title2.bold())
                if let batch, let header = request.header, let i = batch.targets.firstIndex(of: header) {
                    Text("Limpar cofre \(i + 1) de \(batch.targets.count) · \(header.title)")
                        .font(.subheadline).foregroundStyle(palette.muted)
                }
                if step == .choose {
                    XauXatSettingsCard(palette: palette) {
                        Button { method = .separate; step = .app } label: {
                            XauXatSettingsRow(palette: palette, symbol: "number", title: "PIN próprio do cofre")
                        }
                        .accessibilityIdentifier("vault.separate")
                        Button { method = .app; step = .app } label: {
                            XauXatSettingsRow(palette: palette, symbol: "lock", title: "Usar o PIN da aplicação")
                        }
                        .accessibilityIdentifier("vault.app")
                        Button { unavailable = true } label: {
                            XauXatSettingsRow(palette: palette, symbol: "faceid", title: "Usar Face ID",
                                              showSeparator: false)
                        }
                    }
                    .buttonStyle(.plain)
                } else {
                    if step == .create {
                        Text("Escolhe um PIN próprio de 6 dígitos. Se o esqueceres, não o podes recuperar.")
                            .foregroundStyle(palette.muted)
                    }
                    ZStack {
                        HStack(spacing: 16) {
                            ForEach(0..<6, id: \.self) { i in
                                Circle().fill(i < pin.count ? palette.ivory : Color.clear)
                                    .overlay(Circle().stroke(palette.ivory, lineWidth: 1))
                                    .frame(width: 21, height: 21)
                            }
                        }.accessibilityHidden(true)
                        SecureField("", text: Binding(get: { pin }, set: { value in
                            pin = String(value.filter { $0.isASCII && $0.isNumber }.prefix(6))
                            feedback = nil
                        }))
                        .focused($focused)
                        .keyboardType(.numberPad)
                        .foregroundColor(.clear).tint(.clear)
                        .frame(height: 44)
                        .disabled(working || pinStatus.blocked || updated)
                        .accessibilityLabel("PIN de seis dígitos")
                        .accessibilityIdentifier("vault.pin")
                    }
                    .contentShape(Rectangle())
                    .onTapGesture { focused = !pinStatus.blocked }
                    .onAppear { focused = !pinStatus.blocked }
                    .task(id: working ? nil : step) { if !working && !updated { await watchPIN() } }
                    if let message = pinStatus.message ?? feedback {
                        Text(verbatim: message).monospacedDigit().foregroundStyle(palette.danger)
                    }
                    XauXatPrimaryButton(label: "Continuar", enabled: pin.count == 6 && !working &&
                                        !pinStatus.blocked && !updated, action: submit)
                        .accessibilityIdentifier("vault.submit")
                    if working { ProgressView() }
                }
            }
            .foregroundStyle(palette.ink).multilineTextAlignment(.center).padding(.horizontal, 22)
        }
    }

    private func watchPIN() async {
        if step == .app || (step == .unlock && request.header?.method == .app) {
            await profile.watchPIN()
        } else if step == .unlock, let header = request.header {
            do {
                while current && !Task.isCancelled {
                    let (status, delay) = try await VaultStore.shared.pinStatus(request.scope, header: header)
                    guard current, !Task.isCancelled, step == .unlock else { return }
                    separateStatus = status
                    guard let delay else { return }
                    while current && !Task.isCancelled {
                        let time = delay.remaining(at: .now)
                        if time <= 0 { break }
                        separateStatus = .waiting(Int(ceil(time)))
                        try await Task.sleep(nanoseconds: 1_000_000_000)
                    }
                }
            } catch {
                if current && !Task.isCancelled { feedback = PersonalVault.Failure.unavailable.message }
            }
        }
    }

    private var editor: some View {
        XauXatSettingsPage {
            XauXatSettingsSection {
                TextField("Nome do cofre", text: $title)
                    .autocorrectionDisabled()
                    .onChange(of: title) { title = String($0.prefix(40)) }
                    .xauXatSettingsField()
                    .accessibilityIdentifier("vault.title")
                XauXatSettingsDivider()
                HStack {
                    Text("Cor do ícone")
                    Spacer()
                    Picker("Cor do ícone", selection: $tint) {
                        Text("Predefinida").tag(PersonalVault.Tint?.none)
                        ForEach(PersonalVault.Tint.allCases, id: \.self) { choice in
                            Label { Text(choice.label) } icon: {
                                Image(systemName: "lock.square.fill").foregroundColor(choice.color)
                            }
                            .tag(Optional(choice))
                        }
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                }
                .xauXatSettingsField()
            }
            .disabled(working)
            if let feedback { Text(verbatim: feedback).foregroundStyle(palette.danger) }
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Guardar", action: submit)
                    .disabled(working || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .accessibilityIdentifier("vault.saveSettings")
            }
        }
    }

    private func clear(revoke: Bool = true) {
        if revoke { request.scope.view.revoke() }
        focused = false
        pin = ""
        first = ""
        title = ""
        session = nil
        proof = nil
        authority = nil
        feedback = nil
    }

    private func close() {
        clear()
        dismiss()
    }

    private func submit() {
        guard current, !working, !pinStatus.blocked, !updated else { return }
        let candidate = pin
        pin = ""
        feedback = nil
        if step == .create { first = candidate; step = .confirm; return }
        if step == .confirm && first != candidate {
            first = ""
            feedback = "Os PIN não coincidem. Escolhe novamente o PIN do cofre."
            step = .create
            return
        }
        first = ""
        working = true
        Task { @MainActor in
            defer { working = false }
            do { try await proceed(candidate) }
            catch {
                guard current else { return }
                if step == .confirm { step = .create }
                if case let PersonalVault.Failure.rejected(status) = error { separateStatus = status }
                else if let issue = error as? PersonalVault.Failure { feedback = issue.message }
                else if case ConversationLock.Issue.denied = error { feedback = nil }
                else { feedback = PersonalVault.Failure.unavailable.message }
            }
        }
    }

    private func proceed(_ pin: String) async throws {
        guard current else { return }
        let scope = request.scope
        let store = VaultStore.shared
        switch step {
        case .app:
            let grant = try await profile.vaultAuthority(pin, owner: scope.owner, vault: request.vault)
            guard current else { return }
            if method == .separate {
                authority = grant
                step = .create
                return
            }
            try await saveProtection(grant, pin: nil)
        case .unlock:
            guard let header = request.header else { throw PersonalVault.Failure.stale }
            let grant: XauProfile.VaultAuthority?
            if header.method == .app {
                grant = try await profile.vaultAuthority(pin, owner: scope.owner, vault: request.vault)
                guard current else { return }
            } else { grant = nil }
            let separate = header.method == .separate ? pin : nil
            if let batch {
                guard request.action == .clear, let approved else { throw PersonalVault.Failure.stale }
                let result = try await store.authorizeClear(scope, selection: batch, header: header,
                                                           authority: grant, pin: separate)
                guard current else { return }
                approved(result)
                return
            }
            if case .protection(let change) = request.action {
                let approved = try await store.authorizeLock(scope, header: header, authority: grant, pin: separate)
                guard current else { return }
                switch change {
                case .individual:
                    try await store.changeLock(approved, previous: request.previous, change: change)
                    saved()
                case .use, .renewPIN:
                    proof = approved
                    if let grant {
                        authority = grant
                        step = .create
                    } else { step = .app }
                }
                return
            }
            accept(try await store.open(scope, header: header, authority: grant, pin: separate))
        case .confirm:
            guard let authority else { throw PersonalVault.Failure.stale }
            try await saveProtection(authority, pin: pin)
        case .edit:
            guard let session else { throw PersonalVault.Failure.stale }
            _ = try await store.rename(session, title: title, tint: tint)
            close()
        case .clear:
            guard let session, request.action == .clear else { throw PersonalVault.Failure.stale }
            _ = try await store.mutate(session, .delete(session.document.notes))
            close()
        default: break
        }
    }

    private func saveProtection(_ grant: XauProfile.VaultAuthority, pin: String?) async throws {
        guard current else { return }
        if request.header != nil {
            guard case .protection(let change) = request.action, let proof else { throw PersonalVault.Failure.stale }
            try await VaultStore.shared.changeLock(proof, previous: request.previous, change: change,
                                                   authority: grant, pin: pin)
            saved()
        } else {
            let result = try await VaultStore.shared.create(request.scope, id: request.vault,
                                                            previous: request.previous, authority: grant, pin: pin)
            if case .protection = request.action { saved() }
            else { accept(result) }
        }
    }

    private func saved() {
        guard current else { return }
        focused = false
        authority = nil
        proof = nil
        updated = true
    }

    private func accept(_ result: PersonalVault.Session) {
        guard current else { return }
        authority = nil
        session = result
        switch request.action {
        case .protection: close()
        case .edit:
            title = result.header.title
            tint = result.header.tint
            step = .edit
        case .open: step = .notes
        case .clear: step = .clear
        }
    }
}
