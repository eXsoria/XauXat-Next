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
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @FocusState private var focused: Bool
    @State private var pin = ""
    @State private var warning: String?
    @State private var work: Task<Void, Never>?
    private var palette: XauXatPalette { XauXatPalette(scheme) }
    private var enabling: Bool { mode == .biometric }
    private var ready: Bool {
        scene == .active && work == nil && !profile.busy && !profile.pinStatus.blocked && pin.count == 6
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
                    .accessibilityLabel("Cancelar")
                }
                Image(systemName: "lock").font(.largeTitle).padding(.top, 22)
                Text("Confirma o PIN da aplicação").font(.title2.bold())
                if enabling {
                    Text("Ativa a biometria para desbloquear o XauXat neste iPhone. O PIN continua disponível e é necessário para mudar esta definição.")
                        .foregroundStyle(palette.muted)
                } else {
                    Text("O XauXat vai voltar a pedir o PIN da aplicação sempre que o desbloqueares.")
                        .foregroundStyle(palette.muted)
                }
                SecureField("PIN de seis dígitos", text: Binding(get: { pin }, set: { value in
                    pin = String(value.filter { $0.isASCII && $0.isNumber }.prefix(6))
                    warning = nil
                }))
                .keyboardType(.numberPad)
                .focused($focused)
                .frame(minHeight: 44)
                .disabled(work != nil || profile.pinStatus.blocked)
                .accessibilityIdentifier("appLock.confirmPIN")
                if let message = warning ?? profile.pinStatus.message {
                    Text(verbatim: message).monospacedDigit().foregroundStyle(palette.danger)
                }
                XauXatPrimaryButton(label: enabling ? "Ativar biometria" : "Usar apenas o PIN",
                                    enabled: ready, action: submit)
                    .accessibilityIdentifier("appLock.confirm")
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(palette.ink)
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
        }
        .background(palette.background.ignoresSafeArea())
        .interactiveDismissDisabled(work != nil)
        .privacySensitive()
        .onAppear { focused = !profile.pinStatus.blocked }
        .onChange(of: profile.pinStatus.blocked) { blocked in
            if blocked { pin = "" }
            focused = !blocked && scene == .active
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
        focused = false
        warning = nil
        work = Task {
            defer { work = nil }
            let failure = await profile.changeBiometrics(enabled: enabling, pin: candidate)
            guard !Task.isCancelled, profile.name != nil else { return }
            guard let failure else { dismiss(); return }
            warning = failure == profile.pinStatus.message ? nil : failure
            focused = !profile.pinStatus.blocked && scene == .active
        }
    }

    private func clear() {
        work?.cancel()
        work = nil
        pin = ""
        warning = nil
        focused = false
    }
}
