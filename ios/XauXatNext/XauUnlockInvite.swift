// Contact access sheet adapted from NewChatView of XauXat 370.
import SwiftUI

struct XauUnlockInvite: View {
    let request: XauInviteGuard
    let finish: (XauLegacyInvite.Invitation) -> Void
    let cancel: () -> Void
    @EnvironmentObject private var profile: XauProfile
    @Environment(\.scenePhase) private var scene
    @State private var entered = ""
    @State private var error: String?
    @State private var permit: ProfilePermit?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 18) {
            Image(systemName: "lock.fill").font(.largeTitle).accessibilityHidden(true)
            Text("Código de convite").font(.title2.bold())
            Text("Introduz o código de 12 caracteres que recebeste em separado.")
                .multilineTextAlignment(.center)
            SecureField("Código", text: $entered)
                .textInputAutocapitalization(.characters)
                .disableAutocorrection(true)
                .keyboardType(.asciiCapable)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .disabled(permit != nil)
                .accessibilityIdentifier("invite.code.input")
                .onSubmit(unlock)
            if let error { Text(verbatim: error).foregroundStyle(.red).font(.footnote) }
            if permit != nil { ProgressView() }
            XauXatPrimaryButton(label: "Desbloquear", enabled: ready, action: unlock)
                .accessibilityIdentifier("invite.code.unlock")
            Button("Ler outro código QR") { reset(); cancel() }
        }
        .privacySensitive()
        .onAppear { focused = true }
        .onDisappear(perform: reset)
        .onChange(of: scene) { if $0 != .active { reset() } }
        .onChange(of: profile.slotID) { if $0 != request.owner { reset(); cancel() } }
    }

    private var ready: Bool {
        scene == .active && profile.slotID == request.owner && permit == nil &&
            (try? XauInviteGuard.normalize(entered)) != nil
    }

    private func reset() {
        permit?.revoke()
        permit = nil
        entered = ""
        error = nil
    }

    private func unlock() {
        guard ready else { return }
        let current = ProfilePermit()
        let input = entered
        entered = ""
        error = nil
        permit = current
        focused = false
        Task { @MainActor in
            defer { if permit === current { permit = nil } }
            do {
                let value = try await XauInviteAccess.shared.unlock(request, code: input, permit: current)
                guard scene == .active, profile.slotID == request.owner, current === permit else { return }
                finish(value)
            } catch {
                guard scene == .active, profile.slotID == request.owner, current === permit else { return }
                switch error {
                case XauInviteGuard.Failure.later(let seconds):
                    self.error = "Não foi possível desbloquear. Tenta novamente dentro de \(seconds) s."
                case XauInviteGuard.Failure.expired:
                    self.error = "O convite expirou."
                case XauLegacyInvite.Failure.unsupported:
                    self.error = "Este convite ainda não é compatível. Pede um convite pessoal de utilização única."
                case XauInviteGuard.Failure.unavailable:
                    self.error = "Não foi possível aceder ao Porta-chaves. Volta a desbloquear a aplicação."
                default:
                    self.error = "Este convite não é válido."
                }
                focused = true
            }
        }
    }
}
