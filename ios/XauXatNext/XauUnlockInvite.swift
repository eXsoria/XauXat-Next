// Contact access sheet adapted from NewChatView of XauXat 370.
// NewChatView.swift, eXsoria/XauXat 8d263036, AGPL-3.0-only.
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
    @State private var prompting = false

    var body: some View {
        VStack(spacing: 16) {
            if permit != nil {
                ProgressView("A verificar o convite…")
            } else if !prompting {
                if let error {
                    Text(verbatim: error).foregroundStyle(.red).font(.footnote)
                        .multilineTextAlignment(.center)
                }
                Button("Introduzir código de convite") { prompting = true }
            }
            Button("Ler outro código QR") { reset(); cancel() }
        }
        .privacySensitive()
        .alert("Código de convite", isPresented: $prompting) {
            SecureField("XXXX-XXXX-XXXX", text: $entered)
                .textContentType(.oneTimeCode)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .accessibilityIdentifier("invite.code.input")
            Button("Cancelar", role: .cancel) { reset(); cancel() }
            Button("Desbloquear", action: unlock)
                .accessibilityIdentifier("invite.code.unlock")
        } message: {
            Text("Introduz o código que recebeste em separado. O código é verificado neste dispositivo e nunca é enviado.")
        }
        .onAppear { prompting = scene == .active && profile.slotID == request.owner }
        .onDisappear(perform: reset)
        .onChange(of: scene) { next in
            if next != .active { reset() }
            else if profile.slotID == request.owner { prompting = true }
        }
        .onChange(of: profile.slotID) { if $0 != request.owner { reset(); cancel() } }
    }

    private var ready: Bool {
        scene == .active && profile.slotID == request.owner && permit == nil &&
            (try? XauInviteGuard.normalize(entered)) != nil
    }

    private func reset() {
        prompting = false
        permit?.revoke()
        permit = nil
        entered = ""
        error = nil
    }

    private func unlock() {
        guard ready else {
            entered = ""
            if scene == .active, profile.slotID == request.owner, permit == nil {
                error = "Introduz os 12 caracteres do código de convite."
            }
            return
        }
        let current = ProfilePermit()
        let input = entered
        entered = ""
        error = nil
        permit = current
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
            }
        }
    }
}
