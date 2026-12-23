// XauXat 370, Shared/Views/UserSettings/UserProfile.swift.
// Evgeny Poberezkin, copyright © 2022 SimpleX Chat. See ios/NOTICE.md.
import SwiftUI

struct XauProfileNameField: View {
    @Binding var name: String
    let focus: FocusState<Bool>.Binding
    let invalid: Bool
    let palette: XauXatPalette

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
                    Image(systemName: "exclamationmark.circle")
                        .foregroundStyle(palette.danger)
                        .accessibilityHidden(true)
                }
            }
            .font(.system(size: 14))
            .frame(minHeight: 59)
            if invalid {
                Text("Confirma o teu nome antes de guardar. Usa um nome mais curto, numa só linha e sem caracteres de controlo.")
                    .font(.footnote)
                    .foregroundStyle(palette.danger)
                    .padding(.bottom, 12)
                    .accessibilityIdentifier("account.name.invalid")
            }
        }
        .padding(.horizontal, 16)
    }
}
