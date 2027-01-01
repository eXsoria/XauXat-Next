// Adaptado do XauXat 141caa446 (build 368), apps/ios/Shared/Views/XauXatHomeView.swift.
// 2026-12-22 · Perfil local, proteção e ligação do Next. Ver ios/NOTICE.md e LICENSE.reference.
import SwiftUI
import UIKit

// XauXat 0.0.1 · 8d263036 · apps/ios/Shared/Views/XauXatHomeView.swift · AGPLv3.
@MainActor
struct XauXatSettingsHome: View {
    let name: String
    @ObservedObject var account: XauProfile
    @ObservedObject var directory: XauConversations
    @ObservedObject var plus = XauXatPlusEntitlements.shared
    @Binding var theme: XauXatThemeMode
    let lock: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    private var palette: XauXatPalette { XauXatPalette(colorScheme) }

    @State private var showProfile = false
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .headline) private var nameSize: CGFloat = 18
    @ScaledMetric(relativeTo: .footnote) private var bioSize: CGFloat = 13

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                profile
                plan
                application
                connection
                support
                localControls
            }
            .padding(.horizontal, 22)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $showProfile) {
            XauSettingsProfile(name: name, account: account, directory: directory)
        }
    }

    private var plusStatusLabel: String {
        if plus.access.includedInBuild { return "Incluído" }
        switch plus.access.status {
        case .active: return "Ativo"
        case .checking: return "A verificar"
        case .notPurchased, .expired, .revoked, .unverified, .unavailable: return "Free"
        }
    }

    private var canCreateIdentities: Bool {
        plus.isAuthorized(for: .multipleIdentities)
    }

    private var profileSubtitle: String {
        guard let bio = account.publication?.details.trimmed.bio, !bio.isEmpty else {
            return "A tua identidade privada"
        }
        return bio
    }

    private var profile: some View {
        Button { showProfile = true } label: {
            HStack(spacing: 14) {
                XauAccountImage(photo: account.publication?.photo, size: 64)
                VStack(alignment: .leading, spacing: 5) {
                    Text(verbatim: name)
                        .font(.system(size: textSize.isAccessibilitySize ? nameSize : 18, weight: .bold, design: .default))
                        .foregroundStyle(palette.ink)
                        .lineLimit(textSize.isAccessibilitySize ? nil : 1)
                    Text(verbatim: profileSubtitle)
                        .font(.system(size: textSize.isAccessibilitySize ? bioSize : 13, weight: .regular, design: .default))
                        .foregroundStyle(palette.muted)
                        .lineLimit(textSize.isAccessibilitySize ? nil : 1)
                }
                .multilineTextAlignment(.leading)
                Spacer()
                Image(systemName: "arrow.right").foregroundStyle(palette.faint)
            }
            .padding(16)
            .background(palette.surface)
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        .accessibilityLabel("Abrir o teu perfil")
        .accessibilityIdentifier("account.profile")
        .privacySensitive()
    }

    @ViewBuilder private var plan: some View {
        XauXatSectionTitle("PLANO", palette: palette).padding(.top, 26)
        XauXatSettingsCard(palette: palette) {
            NavigationLink {
                XauXatPlusView(plus: plus)
                    .navigationTitle("XauXat Plus")
                    .navigationBarTitleDisplayMode(.inline)
            } label: {
                XauXatSettingsRow(palette: palette, symbol: "plus.circle",
                                  title: "XauXat Plus", value: plusStatusLabel, showSeparator: false)
            }
            .accessibilityHint("Consulta a subscrição ou restaura compras")
            .accessibilityIdentifier("account.plus")
        }
    }

    @ViewBuilder private var application: some View {
        XauXatSectionTitle("APLICAÇÃO", palette: palette).padding(.top, 26)
        XauXatSettingsCard(palette: palette) {
            if canCreateIdentities || account.identityCount > 1 {
                NavigationLink { XauSettingsIdentities() } label: {
                    XauXatSettingsRow(
                        palette: palette,
                        symbol: "person.2",
                        title: "Identidades",
                        value: canCreateIdentities ? "\(account.identityCount)" : "Existentes"
                    )
                }
                .accessibilityHint(canCreateIdentities
                    ? "Cria, alterna e protege identidades XauXat separadas"
                    : "Gere identidades existentes. Para criar novas identidades precisas de XauXat Plus.")
                .accessibilityIdentifier("account.identities")
            } else {
                NavigationLink {
                    XauXatPlusView(plus: plus)
                        .navigationTitle("XauXat Plus")
                        .navigationBarTitleDisplayMode(.inline)
                } label: {
                    XauXatSettingsRow(
                        palette: palette,
                        symbol: "person.2",
                        title: "Identidades",
                        value: "Plus"
                    )
                }
                .accessibilityHint("Desbloqueia várias identidades com o XauXat Plus")
                .accessibilityIdentifier("account.identities")
            }
            NavigationLink { XauSettingsPrivacy(name: name, photo: account.publication?.photo) } label: {
                XauXatSettingsRow(palette: palette, symbol: "lock", title: "Privacidade e segurança")
            }
            .accessibilityIdentifier("account.privacy")
            NavigationLink { XauSettingsNotifications(push: directory.notifications) } label: {
                XauXatSettingsRow(palette: palette, symbol: "bell", title: "Notificações")
            }
            .accessibilityIdentifier("account.notifications")
            if let owner = account.slotID {
                NavigationLink { XauCallSettings(owner: owner) } label: {
                    XauXatSettingsRow(palette: palette, symbol: "phone", title: "Chamadas")
                }
                .id(owner)
                .accessibilityIdentifier("account.calls")
            }
            NavigationLink { XauXatAppearanceView(selection: $theme) } label: {
                XauXatSettingsRow(palette: palette, symbol: "paintpalette",
                                  title: "Aspeto", showSeparator: false)
            }
            .accessibilityIdentifier("xauxat.settings.appearance")
        }
    }

    @ViewBuilder private var connection: some View {
        XauXatSectionTitle("LIGAÇÃO", palette: palette).padding(.top, 26)
        XauXatSettingsCard(palette: palette) {
            NavigationLink { XauSettingsConnection(directory: directory) } label: {
                XauXatSettingsRow(palette: palette, symbol: "network", title: "Ligação privada",
                                  value: directory.connected ? "Tor ativo" : "Sem ligação", showSeparator: false)
            }
            .accessibilityIdentifier("settings.tor")
        }
    }

    @ViewBuilder private var support: some View {
        XauXatSectionTitle("APOIO", palette: palette).padding(.top, 26)
        XauXatSettingsCard(palette: palette) {
            NavigationLink {
                XauSettingsHelp()
                    .navigationTitle("Apoio do XauXat")
                    .navigationBarTitleDisplayMode(.inline)
            } label: {
                XauXatSettingsRow(palette: palette, symbol: "questionmark.circle", title: "Ajuda e apoio")
            }
            .accessibilityIdentifier("account.help")
            NavigationLink { XauSettingsAbout() } label: {
                XauXatSettingsRow(palette: palette, symbol: "info.circle", title: "Acerca do XauXat",
                                  value: XauSettingsAbout.version, showSeparator: false)
            }
            .accessibilityIdentifier("account.about")
        }
    }

    @ViewBuilder private var localControls: some View {
        XauXatSettingsCard(palette: palette) {
            Button(action: lock) {
                XauXatSettingsRow(palette: palette, symbol: "lock", title: "Trancar o XauXat",
                                  showSeparator: directory.access != nil)
            }
            .accessibilityIdentifier("settings.lock")
            if let access = directory.access {
                Link(destination: access.source) {
                    XauXatSettingsRow(palette: palette, symbol: "chevron.left.forwardslash.chevron.right",
                                      title: "Código desta versão", value: "\(access.version) (\(access.build))")
                }
                Link(destination: access.terms) {
                    XauXatSettingsRow(palette: palette, symbol: "doc.text", title: "Condições de utilização",
                                      showSeparator: false)
                }
            }
        }
        .padding(.top, 26)
    }
}

enum XauXatThemeMode: String, CaseIterable, Identifiable {
    case dark, light, system

    var id: Self { self }

    var label: String {
        switch self {
        case .dark: return "Escuro"
        case .light: return "Claro"
        case .system: return "Sistema"
        }
    }

    var scheme: ColorScheme? {
        switch self {
        case .dark: return .dark
        case .light: return .light
        case .system: return nil
        }
    }
}

// XauXat 370, XauXatHomeView.applyIcon. The system holds the selection
// for the app, independently of themes, profiles and protected identities.
private extension XauXatThemeMode {
    var alternateIconName: String? {
        switch self {
        case .dark: return "DarkAppIcon"
        case .light: return "LightAppIcon"
        case .system: return nil
        }
    }
}

// XauXat 0.0.1 · 8d263036 · apps/ios/Shared/Views/XauXatHomeView.swift · AGPLv3.
@MainActor
struct XauXatAppearanceView: View {
    @EnvironmentObject private var profile: XauProfile
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scene
    @Binding var selection: XauXatThemeMode
    @State private var iconName: String?
    @State private var updatingIcon = false
    @State private var failed = false
    @Environment(\.dynamicTypeSize) private var textSize
    @ScaledMetric(relativeTo: .caption) private var accessibleCardSize: CGFloat = 10

    private var choices: AnyLayout {
        textSize >= .xxxLarge ? AnyLayout(VStackLayout(spacing: 8)) : AnyLayout(HStackLayout(spacing: 8))
    }

    private var palette: XauXatPalette { XauXatPalette(colorScheme) }

    var body: some View {
        XauXatSettingsPage(spacing: 0) {
            XauXatSectionTitle("TEMA", palette: palette)
            choices {
                ForEach(XauXatThemeMode.allCases) { mode in
                    Button { selection = mode } label: {
                        themeCard(mode)
                    }
                    .accessibilityLabel("Tema \(mode.label)")
                    .accessibilityIdentifier("xauxat.settings.theme.\(mode.rawValue)")
                    .accessibilityAddTraits(selection == mode ? .isSelected : [])
                }
            }

            Text("O XauXat mantém a mesma paleta discreta e de baixo contraste nos modos claro e escuro.")
                .font(.system(size: 11, weight: .regular, design: .default))
                .foregroundStyle(palette.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 5)
                .padding(.top, 18)

            XauXatSectionTitle("ÍCONE DA APLICAÇÃO", palette: palette).padding(.top, 34)
            choices {
                ForEach(XauXatThemeMode.allCases) { mode in
                    Button { changeIcon(to: mode) } label: { iconCard(mode) }
                        .accessibilityLabel(mode == .system ? Text("Ícone automático") : Text("Ícone \(mode.label)"))
                        .accessibilityIdentifier("account.icon.\(mode.rawValue)")
                        .accessibilityAddTraits(iconName == mode.alternateIconName ? .isSelected : [])
                        .disabled(updatingIcon || scene != .active)
                }
            }
            Text("Escolhe se o ícone do XauXat fica escuro, claro ou acompanha o aspeto do sistema.")
                .font(.system(size: 11, weight: .regular, design: .default))
                .foregroundStyle(palette.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 5)
                .padding(.top, 18)

            XauProfileThemeButton(profile: profile)
                .id(profile.identityGeneration)
            XauChatShapeSettings(palette: palette)
        }
        .onAppear { iconName = UIApplication.shared.alternateIconName }
        .onChange(of: scene) { if $0 == .active { iconName = UIApplication.shared.alternateIconName } }
        .alert("Não foi possível alterar o ícone.", isPresented: $failed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("O ícone anterior foi mantido. Volta a tentar com a aplicação aberta.")
        }
        .navigationBarHidden(false)
        .navigationTitle("Aspeto")
        .buttonStyle(.plain)
    }

    private func changeIcon(to mode: XauXatThemeMode) {
        let application = UIApplication.shared
        guard scene == .active, !updatingIcon, application.alternateIconName != mode.alternateIconName else { return }
        guard application.supportsAlternateIcons else { failed = true; return }
        updatingIcon = true
        application.setAlternateIconName(mode.alternateIconName) { error in
            let unsuccessful = error != nil
            DispatchQueue.main.async {
                iconName = UIApplication.shared.alternateIconName
                updatingIcon = false
                failed = unsuccessful
            }
        }
    }

    private func themeCard(_ mode: XauXatThemeMode) -> some View {
        VStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                Capsule()
                    .fill(mode == .light
                          ? Color(red: 200 / 255, green: 195 / 255, blue: 187 / 255)
                          : Color(red: 52 / 255, green: 52 / 255, blue: 52 / 255))
                    .frame(width: 54, height: 10)

                Capsule()
                    .fill(mode == .light
                          ? Color(red: 217 / 255, green: 212 / 255, blue: 204 / 255)
                          : Color(red: 32 / 255, green: 32 / 255, blue: 32 / 255))
                    .frame(width: 42, height: 10)
            }
            .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
            .padding(9)
            .background(mode == .light
                        ? Color(red: 238 / 255, green: 234 / 255, blue: 227 / 255)
                        : .black)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

            Text(mode.label)
                .font(.system(size: textSize.isAccessibilitySize ? accessibleCardSize : 10, weight: .regular))
                .foregroundStyle(palette.ink)
        }
        .padding(7)
        .background(palette.surface)
        .overlay {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(
                    selection == mode ? palette.ivory : palette.line,
                    lineWidth: selection == mode ? 2 : 1
                )
        }
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
    }

    private func iconCard(_ mode: XauXatThemeMode) -> some View {
        VStack(spacing: 8) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(palette.surface)

                if mode == .system {
                    HStack(spacing: 0) {
                        iconPreview(light: true)
                            .frame(maxWidth: .infinity)

                        iconPreview(light: false)
                            .frame(maxWidth: .infinity)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                } else {
                    iconPreview(light: mode == .light)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 90, maxHeight: 90)

            Text(mode.label)
                .font(.system(size: textSize.isAccessibilitySize ? accessibleCardSize : 10, weight: .regular))
                .foregroundStyle(palette.ink)
        }
        .padding(7)
        .background(palette.surface)
        .overlay {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(
                    iconName == mode.alternateIconName ? palette.ivory : palette.line,
                    lineWidth: iconName == mode.alternateIconName ? 2 : 1
                )
        }
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
    }

    private func iconPreview(light: Bool) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    light
                    ? Color(red: 244 / 255, green: 240 / 255, blue: 232 / 255)
                    : Color.black
                )

            Image("xauxat-mask")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .foregroundStyle(
                    light
                    ? Color.black
                    : Color(red: 222 / 255, green: 206 / 255, blue: 175 / 255)
                )
                .frame(width: 46, height: 46)
        }
    }
}
