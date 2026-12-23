// Perfil e descrição adaptados de XauXat 370, Shared/Views/UserSettings/UserProfile.swift.
// Copyright © 2022 SimpleX Chat, Evgeny Poberezkin. Ver ios/NOTICE.md e LICENSE.reference.
import SwiftUI

struct XauProfileTextFields: View {
    @Binding var details: ProfileDetails
    let palette: XauXatPalette

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("Bio", text: $details.bio)
                .font(.subheadline)
                .foregroundStyle(palette.ink)
                .submitLabel(.done)
                .frame(minHeight: 59)
                .accessibilityIdentifier("account.bio")
            if !details.trimmed.validBio {
                Text("Usa apenas uma linha de texto simples com até 160 bytes.")
                    .font(.footnote).foregroundStyle(palette.danger)
                    .padding(.bottom, 12)
            }
            XauXatSettingsDivider()
            NavigationLink {
                XauProfileDescription(details: $details)
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(details.trimmed.description.isEmpty ? "Adicionar descrição" : "Editar descrição")
                            .font(.subheadline)
                            .foregroundStyle(palette.ink)
                        if !details.trimmed.validDescription {
                            Text("Revê o texto antes de guardar.").font(.footnote).foregroundStyle(palette.danger)
                        } else if !details.trimmed.description.isEmpty {
                            Text(verbatim: details.trimmed.description)
                                .font(.footnote).lineLimit(2).foregroundStyle(palette.muted)
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.forward")
                        .foregroundStyle(palette.muted).accessibilityHidden(true)
                }
                .multilineTextAlignment(.leading)
                .padding(.vertical, 10)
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
