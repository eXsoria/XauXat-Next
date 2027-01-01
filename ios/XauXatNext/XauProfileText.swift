// Perfil e descrição adaptados de XauXat 0.0.1 8d263036, Shared/Views/UserSettings/UserProfile.swift.
// Copyright © 2022 SimpleX Chat, Evgeny Poberezkin. Ver ios/NOTICE.md e LICENSE.reference.
import SwiftUI

struct XauProfileTextFields: View {
    @Binding var details: ProfileDetails
    let palette: XauXatPalette
    @State private var bioNotice = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                TextField("Bio", text: $details.bio)
                    .foregroundStyle(palette.ink)
                    .submitLabel(.done)
                    .accessibilityIdentifier("account.bio")
                if !details.trimmed.validBio {
                    Button { bioNotice = true } label: {
                        Image(systemName: "exclamationmark.circle")
                            .foregroundColor(.red)
                    }
                    .accessibilityLabel("Biografia inválida")
                }
            }
            .frame(minHeight: 59)
            .alert("Biografia inválida", isPresented: $bioNotice) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Usa apenas uma linha de texto simples com até 160 bytes.")
            }
            XauXatSettingsDivider()
            NavigationLink {
                XauProfileDescription(details: $details)
            } label: {
                HStack {
                    Text(details.trimmed.description.isEmpty ? "Adicionar descrição" : "Editar descrição")
                        .foregroundStyle(palette.ink)
                    Spacer()
                    if !details.trimmed.validDescription {
                        Image(systemName: "exclamationmark.circle")
                            .foregroundColor(.red)
                            .accessibilityLabel("Descrição inválida")
                    }
                    Image(systemName: "chevron.right")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(palette.muted.opacity(0.45))
                        .accessibilityHidden(true)
                }
                .frame(minHeight: 59)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("account.description")
        }
        .padding(.horizontal, 16)
        .privacySensitive()
    }
}

private struct XauProfileDescription: View {
    @Binding var details: ProfileDetails
    @Environment(\.colorScheme) private var scheme
    @FocusState private var focused: Bool

    var body: some View {
        let palette = XauXatPalette(scheme)
        let text = details.trimmed
        XauXatSettingsPage(spacing: 0) {
            XauXatSectionTitle("DESCRIÇÃO", palette: palette)
            XauXatSettingsCard(palette: palette) {
                Group {
                    if #available(iOS 16.0, *) {
                        TextField("Introduz uma descrição (opcional)", text: $details.description, axis: .vertical)
                            .lineLimit(6...12)
                    } else {
                        TextEditor(text: $details.description)
                            .frame(minHeight: 160)
                    }
                }
                .focused($focused)
                .foregroundStyle(palette.ink)
                .font(.subheadline)
                .padding(16)
                .accessibilityLabel("Descrição do perfil")
                .accessibilityIdentifier("account.description.text")
            }
            XauXatSettingsFooter {
                Text("\(text.descriptionBytes) de \(ProfileDetails.descriptionLimit) bytes")
                if !text.validDescription {
                    Text("Usa texto simples com até 2048 bytes.").foregroundStyle(palette.danger)
                }
                Text("Volta ao perfil para rever o que vais partilhar e guardar as alterações.")
            }
        }
        .privacySensitive()
        .navigationTitle("Descrição")
        .onAppear { focused = true }
    }
}

/// Never turn text provided by a contact into a link, markdown or an action.
struct XauProfileText: View {
    let details: ProfileDetails
    var body: some View {
        if !details.isEmpty {
            VStack(spacing: 8) {
                if !details.bio.isEmpty {
                    Text(verbatim: details.bio).font(.subheadline)
                        .multilineTextAlignment(.center)
                        .accessibilityIdentifier("people.bio")
                }
                if !details.description.isEmpty {
                    DisclosureGroup("Descrição") {
                        Text(verbatim: details.description)
                            .font(.subheadline).multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 8)
                    }
                    .accessibilityIdentifier("people.description")
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .privacySensitive()
        }
    }
}

struct XauProfileSharing: View {
    let approved: [String: String]
    let accepting: Bool

    var body: some View {
        let details = ProfileDetails.received(bio: approved["bio"], description: approved["description"])
        VStack(spacing: 10) {
            Text(verbatim: ProfilePublication.disclosure(for: approved, accepting: accepting))
            if !details.isEmpty {
                DisclosureGroup("Rever o meu perfil") {
                    XauProfileText(details: details).padding(.vertical, 8)
                }
            }
        }
        .privacySensitive()
    }
}
