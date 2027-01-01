import SwiftUI

// XauXat 370, PrivacySettings and SetAppPasscodeView. See ios/NOTICE.md.
@MainActor
struct XauChangePIN: View {
    @ObservedObject var profile: XauProfile
    let owner: UUID
    enum Mode: String, Identifiable {
        case app, createAlternate, changeAlternate, pauseAlternate, resumeAlternate
        var id: String { rawValue }
    }

    var mode: Mode = .app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool
    @State private var step: Step = .current
    @State private var pin = ""
    @State private var chosen = ""
    @State private var displayName = ""
    @State private var grant: UUID?
    @State private var warning: String?
    @State private var work: Task<Void, Never>?

    private enum Step: String {
        case current, alternateCurrent, create, confirm, review, done
    }

    private var palette: XauXatPalette { XauXatPalette(scheme) }
    private var status: PINStatus { step == .alternateCurrent ? profile.alternateStatus : profile.pinStatus }
    private var challenge: String? {
        guard scene == .active, !profile.busy, step == .current || step == .alternateCurrent else { return nil }
        return "\(step.rawValue)-\(status.blocked)"
    }
    private var title: String {
        switch step {
        case .current: return mode == .app ? "Introduz o PIN atual" : "Confirma o PIN da aplicação"
        case .alternateCurrent: return "Introduz o PIN de disfarce atual"
        case .create: return mode == .app ? "Escolhe o novo PIN" : "Escolhe o novo PIN de disfarce"
        case .confirm: return mode == .app ? "Confirma o novo PIN" : "Confirma o novo PIN de disfarce"
        case .review: return mode == .pauseAlternate ? "Pausar perfil de disfarce?" : "Reativar perfil de disfarce?"
        case .done:
            switch mode {
            case .app: return "PIN alterado"
            case .createAlternate: return "Perfil criado"
            case .changeAlternate: return "PIN de disfarce alterado"
            case .pauseAlternate: return "Perfil em pausa"
            case .resumeAlternate: return "Perfil reativado"
            }
        }
    }

    private var action: LocalizedStringKey {
        if step == .review { return mode == .pauseAlternate ? "Pausar perfil" : "Reativar perfil" }
        guard step == .confirm else { return "Continuar" }
        return mode == .createAlternate ? "Criar perfil" : "Alterar PIN"
    }

    private var ready: Bool {
        profile.slotID == owner && scene == .active && !status.blocked &&
        work == nil && !profile.busy && (step == .review || pin.utf8.count == 6) &&
        (mode != .createAlternate || step == .current || PairedConversation.validName(displayName))
    }

    // SetAppPasscodeView and PasscodeView · eXsoria/XauXat 8d263036.
    private var explanation: String {
        if step == .confirm, profile.biometricsEnabled {
            return "Confirma também com \(DeviceBiometrics.label) para manter o desbloqueio biométrico."
        }
        switch mode {
        case .app: return "Os PINs próprios de conversas e cofres mantêm-se."
        case .pauseAlternate: return "Só o titular do perfil principal pode pôr o perfil de disfarce em pausa."
        default: return "Confirma os dois PINs para aceder a esta opção. O PIN da aplicação mantém-se."
        }
    }

    var body: some View {
        Group {
            if mode != .createAlternate && step != .done && step != .review {
                PasscodeView(passcode: $pin, reason: warning ?? status.message ?? explanation,
                             buttonsEnabled: work == nil && !profile.busy && !status.blocked && scene == .active,
                             title: "\(title)", onCancel: { dismiss() }, submitLabel: action, submit: submit)
                    .id(step)
                    .onChange(of: pin) { if !$0.isEmpty { warning = nil } }
            } else {
                ScrollView {
                    VStack(spacing: 20) {
                        HStack {
                            Spacer()
                            Button { dismiss() } label: {
                                Image(systemName: "xmark").font(.title2).frame(width: 44, height: 44)
                            }
                            .disabled(work != nil)
                            .accessibilityLabel("Fechar")
                        }
                        Image(systemName: step == .done ? "checkmark.circle" : "lock")
                            .font(.largeTitle).padding(.top, 22)
                        Text(verbatim: title).font(.title2.bold())
                        if step == .done {
                            if mode == .app {
                                Text("Usa o novo PIN para abrir a aplicação e tudo o que protegeste com o PIN da aplicação.")
                            } else if profile.alternatePaused {
                                Text("As conversas e os cofres estão guardados. Para voltar a usar este perfil, reativa-o nestas definições.")
                            } else {
                                Text("Tranca a aplicação e introduz o PIN de disfarce para abrir o perfil separado. Usa o PIN habitual para regressar a este perfil.")
                            }
                            XauXatPrimaryButton(label: "Concluído", enabled: true) { dismiss() }
                        } else if step == .review {
                            if mode == .pauseAlternate {
                                Text("O PIN de disfarce deixa de abrir a aplicação. As conversas e os cofres ficam guardados. Para reativar o perfil vais precisar dos dois PINs.")
                            } else {
                                Text("O PIN de disfarce volta a abrir o perfil com as conversas e os cofres que lá guardaste.")
                            }
                            XauXatPrimaryButton(label: action, enabled: ready, action: submit)
                                .accessibilityIdentifier("appLock.alternate.confirm")
                            Button("Cancelar") { dismiss() }.disabled(work != nil)
                        } else {
                            fields
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.vertical, 16)
                    .foregroundStyle(palette.ink)
                    .multilineTextAlignment(.center)
                }
            }
        }
        .background(palette.background.ignoresSafeArea())
        .overlay { if scene != .active { palette.background.ignoresSafeArea() } }
        .privacySensitive()
        .interactiveDismissDisabled(work != nil)
        .onAppear { focused = !status.blocked }
        .onChange(of: status.blocked) { blocked in
            if blocked { pin = "" }
            focused = !blocked && challenge != nil
        }
        .task(id: challenge) {
            guard challenge != nil else { return }
            if step == .current { await profile.watchPIN() }
            else if let grant { await profile.watchPIN(alternateGrant: grant) }
        }
        .onChange(of: profile.slotID) { _ in clear(); dismiss() }
        .onChange(of: scene) { phase in
            // The biometric sheet may suspend the scene during confirmation.
            if phase == .background || (phase == .inactive && work == nil) { clear(); dismiss() }
        }
        .onDisappear(perform: clear)
    }

    @ViewBuilder private var fields: some View {
        if mode == .createAlternate {
            if step == .create {
                TextField("Nome do novo perfil", text: $displayName)
                    .disableAutocorrection(true)
                    .textInputAutocapitalization(.never)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("appLock.alternate.name")
                if !displayName.isEmpty, !PairedConversation.validName(displayName) {
                    Text("Escolhe um nome válido para o perfil.").foregroundStyle(palette.danger)
                }
            } else if step == .confirm {
                Text(verbatim: displayName).font(.headline)
            }
            Text("O novo perfil começa sem conversas, contactos ou cofres. O acesso à aplicação será sempre por PIN.")
                .foregroundStyle(palette.muted)
            if step == .confirm {
                Text("Guarda o novo PIN. Não é possível recuperar o acesso se o perderes.")
                    .font(.footnote).foregroundStyle(palette.muted)
            }
        } else if mode == .changeAlternate || mode == .resumeAlternate {
            Text("Confirma os dois PINs para aceder a esta opção. O PIN da aplicação mantém-se.")
                .foregroundStyle(palette.muted)
        } else if mode == .pauseAlternate {
            Text("Só o titular do perfil principal pode pôr o perfil de disfarce em pausa.")
                .foregroundStyle(palette.muted)
        } else {
            Text("Os PINs próprios de conversas e cofres mantêm-se.").foregroundStyle(palette.muted)
        }
        if step == .confirm, profile.biometricsEnabled {
            Text("Confirma também com \(DeviceBiometrics.label) para manter o desbloqueio biométrico.")
                .font(.footnote).foregroundStyle(palette.muted)
        }
        SecureField("PIN de seis dígitos", text: Binding(get: { pin }, set: { value in
            pin = String(value.filter { $0.isASCII && $0.isNumber }.prefix(6))
            warning = nil
        }))
        .keyboardType(.numberPad)
        .focused($focused)
        .frame(minHeight: 44)
        .disabled(work != nil || status.blocked)
        .accessibilityIdentifier("appLock.changePIN.\(step.rawValue)")
        if let message = warning ?? status.message {
            Text(verbatim: message).monospacedDigit().foregroundStyle(palette.danger)
        }
        if work != nil {
            ProgressView()
        } else {
            XauXatPrimaryButton(label: action, enabled: ready, action: submit)
                .accessibilityIdentifier("appLock.changePIN.submit")
        }
    }

    private func submit() {
        guard ready else { return }
        let candidate = pin
        pin = ""
        warning = nil
        switch step {
        case .current, .alternateCurrent:
            focused = false
            work = Task {
                defer { work = nil }
                do {
                    if step == .current {
                        let id = try await profile.beginPINChange(candidate, owner: owner)
                        guard !Task.isCancelled, profile.slotID == owner, scene == .active else {
                            profile.cancelPINChange(id)
                            return
                        }
                        grant = id
                        switch mode {
                        case .app, .createAlternate: step = .create
                        case .changeAlternate, .resumeAlternate: step = .alternateCurrent
                        case .pauseAlternate: step = .review
                        }
                    } else {
                        guard let grant else { dismiss(); return }
                        try await profile.confirmAlternatePIN(candidate, grant: grant)
                        guard !Task.isCancelled, profile.slotID == owner, scene == .active else {
                            profile.cancelPINChange(grant)
                            dismiss()
                            return
                        }
                        step = mode == .changeAlternate ? .create : .review
                    }
                } catch ConversationLock.Issue.denied(_) {
                    // The shared profile status includes retries and the countdown.
                } catch {
                    warning = "Não foi possível confirmar o PIN. Tenta novamente."
                }
                focused = step != .review && !status.blocked && scene == .active
            }
        case .create:
            chosen = candidate
            step = .confirm
        case .confirm, .review:
            guard let grant else { clear(); dismiss(); return }
            let matched = step == .review || chosen == candidate
            chosen = ""
            guard matched else {
                warning = "Os PINs não coincidem. Escolhe novamente o novo PIN."
                step = .create
                return
            }
            focused = false
            work = Task {
                defer { work = nil }
                let failure: String?
                switch mode {
                case .app: failure = await profile.changePIN(candidate, grant: grant)
                case .createAlternate: failure = await profile.createAlternate(name: displayName, pin: candidate, grant: grant)
                case .changeAlternate: failure = await profile.manageAlternate(.pin(candidate), grant: grant)
                case .pauseAlternate: failure = await profile.manageAlternate(.pause, grant: grant)
                case .resumeAlternate: failure = await profile.manageAlternate(.resume, grant: grant)
                }
                profile.cancelPINChange(grant)
                guard !Task.isCancelled, profile.slotID == owner else { return }
                self.grant = nil
                warning = failure
                step = failure == nil ? .done : .current
                focused = failure != nil && scene == .active && !profile.pinStatus.blocked
            }
        case .done: break
        }
    }

    private func clear() {
        work?.cancel()
        work = nil
        if let grant { profile.cancelPINChange(grant) }
        grant = nil
        pin = ""
        chosen = ""
        displayName = ""
        warning = nil
        focused = false
    }
}
