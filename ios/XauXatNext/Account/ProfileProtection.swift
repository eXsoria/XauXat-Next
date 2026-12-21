// UI local inspirada em UserProfilesView da build 368, eXsoria/XauXat 141caa446.
// Apenas exemplos. A validação e proteção de produção dependem do motor.
import SwiftUI

struct ProfileProtection: View {
    let profile: AccountProfile
    let close: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var example = ""
    @State private var repeated = ""
    @State private var failed = false
    @ObservedObject private var account = AccountSession.shared

    var body: some View {
        let hidden = account.isProtected(profile.id)
        NavigationView {
            XauXatSettingsPage {
                Text(profile.name).font(.headline)
                SecureField("Palavra-passe de exemplo", text: $example)
                    .textInputAutocapitalization(.never).disableAutocorrection(true)
                if !hidden {
                    SecureField("Confirmar palavra-passe", text: $repeated)
                        .textInputAutocapitalization(.never).disableAutocorrection(true)
                }
                Text("Usa apenas uma palavra-passe fictícia. A demonstração guarda-a em memória até fechares o processo.")
                    .font(.footnote)
                if failed { Text("Verifica a palavra-passe e o perfil.").foregroundStyle(.red) }
                XauXatPrimaryButton(label: hidden ? "Mostrar perfil" : "Proteger perfil",
                                    enabled: !example.isEmpty && (hidden || example == repeated)) {
                    guard account.toggleProtection(profile.id, example: example) else { failed = true; return }
                    example = ""
                    repeated = ""
                    close()
                    dismiss()
                }
            }
            .navigationTitle("Perfis protegidos")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
    }
}
