import SwiftUI

// XauXat 370, PrivacySettings and SetAppPasscodeView. See ios/NOTICE.md.
@MainActor
struct XauChangePIN: View {
    @ObservedObject var profile: XauProfile
    let owner: UUID
    var alternate = false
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
        case current, create, confirm, done

        var title: String {
            switch self {
            case .current: return "Introduz o PIN atual"
            case .create: return "Escolhe o novo PIN"
            case .confirm: return "Confirma o novo PIN"
            case .done: return "PIN alterado"
            }
        }
    }

    private var palette: XauXatPalette { XauXatPalette(scheme) }
    private var title: String {
        guard alternate else { return step.title }
        switch step {
        case .current: return "Confirma o PIN da aplicação"
        case .create: return "Escolhe o PIN de disfarce"
        case .confirm: return "Confirma o PIN de disfarce"
        case .done: return "Perfil criado"
        }
    }

    private var action: LocalizedStringKey {
        guard step == .confirm else { return "Continuar" }
        return alternate ? "Criar perfil" : "Alterar PIN"
    }

    private var ready: Bool {
        profile.slotID == owner && scene == .active && !profile.pinStatus.blocked &&
        work == nil && !profile.busy && pin.utf8.count == 6 &&
        (!alternate || step == .current || PairedConversation.validName(displayName))
    }

    var body: some View {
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
                    if alternate {
                        Text("Tranca a aplicação e introduz o PIN de disfarce para abrir o novo perfil. Usa o PIN habitual para regressar a este perfil.")
                    } else {
                        Text("Usa o novo PIN para abrir a aplicação e tudo o que protegeste com o PIN da aplicação.")
                    }
                    XauXatPrimaryButton(label: "Concluído", enabled: true) { dismiss() }
                } else {
                    fields
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            .foregroundStyle(palette.ink)
            .multilineTextAlignment(.center)
        }
        .background(palette.background.ignoresSafeArea())
        .overlay { if scene != .active { palette.background.ignoresSafeArea() } }
        .privacySensitive()
        .interactiveDismissDisabled(work != nil)
        .onAppear { focused = !profile.pinStatus.blocked }
        .onChange(of: profile.pinStatus.blocked) { blocked in
            if blocked { pin = "" }
            focused = !blocked && step == .current && scene == .active
        }
        .task(id: scene == .active && !profile.busy && step == .current ? profile.pinStatus.blocked : nil) {
            if scene == .active && !profile.busy && step == .current { await profile.watchPIN() }
        }
        .onChange(of: profile.slotID) { _ in clear(); dismiss() }
        .onChange(of: scene) { phase in
            // The biometric sheet may suspend the scene during confirmation.
            if phase == .background || (phase == .inactive && work == nil) { clear(); dismiss() }
        }
        .onDisappear(perform: clear)
    }

    @ViewBuilder private var fields: some View {
        if alternate {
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
        .disabled(work != nil || profile.pinStatus.blocked)
        .accessibilityIdentifier("appLock.changePIN.\(step.rawValue)")
        if let message = warning ?? profile.pinStatus.message {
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
        case .current:
            focused = false
            work = Task {
                defer { work = nil }
                do {
                    let id = try await profile.beginPINChange(candidate, owner: owner)
                    guard !Task.isCancelled, profile.slotID == owner, scene == .active else {
                        profile.cancelPINChange(id)
                        return
                    }
                    grant = id
                    step = .create
                } catch ConversationLock.Issue.denied(_) {
                    // The shared profile status includes retries and the countdown.
                } catch {
                    warning = "Não foi possível confirmar o PIN. Tenta novamente."
                }
                focused = !profile.pinStatus.blocked && scene == .active
            }
        case .create:
            chosen = candidate
            step = .confirm
        case .confirm:
            guard let grant else { clear(); dismiss(); return }
            let matched = chosen == candidate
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
                if alternate {
                    failure = await profile.createAlternate(name: displayName, pin: candidate, grant: grant)
                } else {
                    failure = await profile.changePIN(candidate, grant: grant)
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
