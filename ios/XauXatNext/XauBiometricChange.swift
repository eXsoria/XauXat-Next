// XauXat 8d263036 · LocalAuth/PasscodeView.swift · AGPL-3.0
import SwiftUI

@MainActor
struct XauBiometricChange: View {
    enum Mode: String, Identifiable {
        case pin, biometric
        var id: String { rawValue }
    }

    @ObservedObject var profile: XauProfile
    let mode: Mode
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @State private var pin = ""
    @State private var warning: String?
    @State private var work: Task<Void, Never>?
    private var enabling: Bool { mode == .biometric }
    private var ready: Bool {
        scene == .active && work == nil && !profile.busy && !profile.pinStatus.blocked && pin.count == 6
    }

    var body: some View {
        let explanation = enabling
            ? "Ativa a biometria para desbloquear o XauXat neste iPhone. O PIN continua disponível e é necessário para mudar esta definição."
            : "O XauXat vai voltar a pedir o PIN da aplicação sempre que o desbloqueares."
        return PasscodeView(passcode: $pin, reason: warning ?? profile.pinStatus.message ?? explanation,
                            buttonsEnabled: scene == .active && work == nil && !profile.busy && !profile.pinStatus.blocked,
                            title: "Confirma o PIN da aplicação", cancelEntry: { dismiss() },
                            submitLabel: enabling ? "Ativar biometria" : "Usar apenas o PIN", submit: submit)
        .onChange(of: pin) { if !$0.isEmpty { warning = nil } }
        .interactiveDismissDisabled(work != nil)
        .privacySensitive()
        .onChange(of: profile.pinStatus.blocked) { blocked in
            if blocked { pin = "" }
        }
        .task(id: scene == .active && !profile.busy ? profile.pinStatus.blocked : nil) {
            if scene == .active && !profile.busy { await profile.watchPIN() }
        }
        .onChange(of: scene) { phase in
            if phase == .background { clear() }
        }
        .onDisappear(perform: clear)
    }

    private func submit() {
        guard ready else { return }
        let candidate = pin
        pin = ""
        warning = nil
        work = Task {
            defer { work = nil }
            let failure = await profile.changeBiometrics(enabled: enabling, pin: candidate)
            guard !Task.isCancelled, profile.name != nil else { return }
            guard let failure else { dismiss(); return }
            warning = failure == profile.pinStatus.message ? nil : failure
        }
    }

    private func clear() {
        work?.cancel()
        work = nil
        pin = ""
        warning = nil
    }
}
