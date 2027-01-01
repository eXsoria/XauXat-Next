// XauXat 0.0.1 8d263036, Shared/Views/UserSettings/UserProfile.swift.
// Evgeny Poberezkin, copyright © 2022 SimpleX Chat. See ios/NOTICE.md.
import SwiftUI

struct XauProfileNameField: View {
    @Binding var name: String
    let focus: FocusState<Bool>.Binding
    let invalid: Bool
    let palette: XauXatPalette
    @State private var invalidNotice = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                TextField("Introduz o teu nome…", text: $name)
                    .focused(focus)
                    .textContentType(.nickname)
                    .disableAutocorrection(true)
                    .submitLabel(.done)
                    .onSubmit { focus.wrappedValue = false }
                    .foregroundStyle(palette.ink)
                    .privacySensitive()
                    .accessibilityLabel("Nome do perfil")
                    .accessibilityIdentifier("account.name")
                if invalid {
                    Button { invalidNotice = true } label: {
                        Image(systemName: "exclamationmark.circle")
                            .foregroundColor(.red)
                    }
                    .accessibilityLabel("Nome inválido")
                    .accessibilityIdentifier("account.name.invalid")
                }
            }
            .font(.system(size: 14))
            .frame(minHeight: 59)
        }
        .alert("Nome inválido", isPresented: $invalidNotice) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Usa um nome mais curto, numa só linha e sem caracteres de controlo.")
        }
        .padding(.horizontal, 16)
    }
}
