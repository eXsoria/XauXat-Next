// Adaptado de eXsoria/XauXat, 141caa446 (build 368), apps/ios/Shared/Views/XauXatHomeView.swift.
// Perfil de demonstração e tema em memória. Os ecrãs não consultam serviços nem pedem permissões.
// 2026-12-21 · UI isolada para iOS. Ver ios/README.md e LICENSE.reference.

import SwiftUI

struct XauXatSettingsHome: View {
    let palette: XauXatPalette
    @Binding var theme: XauXatThemeMode

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 14) {
                    XauXatAvatar(name: "XauXat", size: 64)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("XauXat")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(palette.ink)
                        Text("Perfil de demonstração")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.muted)
                    }
                    Spacer()
                }
                .padding(16)
                .background(palette.surface)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .accessibilityElement(children: .combine)

                XauXatSectionTitle("PLANO", palette: palette)
                    .padding(.top, 26)
                XauXatSettingsCard(palette: palette) {
                    XauXatSettingsRow(palette: palette, symbol: "plus.circle", title: "XauXat Plus", showSeparator: false)
                        .disabled(true)
                }

                XauXatSectionTitle("APLICAÇÃO", palette: palette)
                    .padding(.top, 26)
                XauXatSettingsCard(palette: palette) {
                    XauXatSettingsRow(palette: palette, symbol: "person.2", title: "Identidades")
                        .disabled(true)
                    NavigationLink {
                        XauXatPrivacyView()
                    } label: {
                        XauXatSettingsRow(palette: palette, symbol: "lock", title: "Privacidade e segurança")
                    }
                    NavigationLink {
                        XauXatNotificationsView()
                    } label: {
                        XauXatSettingsRow(palette: palette, symbol: "bell", title: "Notificações")
                    }
                    NavigationLink {
                        XauXatAppearanceView(selection: $theme)
                    } label: {
                        XauXatSettingsRow(palette: palette, symbol: "paintpalette", title: "Aspeto", showSeparator: false)
                    }
                    .accessibilityIdentifier("xauxat.settings.appearance")
                }

                XauXatSectionTitle("LIGAÇÃO", palette: palette)
                    .padding(.top, 26)
                XauXatSettingsCard(palette: palette) {
                    XauXatSettingsRow(
                        palette: palette,
                        symbol: "network",
                        title: "Ligação privada",
                        value: "Sem ligação",
                        showSeparator: false
                    )
                    .disabled(true)
                }

                XauXatSectionTitle("APOIO", palette: palette)
                    .padding(.top, 26)
                XauXatSettingsCard(palette: palette) {
                    NavigationLink {
                        XauXatHelpDestination()
                    } label: {
                        XauXatSettingsRow(palette: palette, symbol: "questionmark.circle", title: "Ajuda e apoio")
                    }
                    NavigationLink {
                        XauXatAboutView()
                    } label: {
                        XauXatSettingsRow(palette: palette, symbol: "info.circle", title: "Acerca do XauXat", showSeparator: false)
                    }
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .buttonStyle(.plain)
    }
}

private struct XauXatPrivacyView: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = XauXatPalette(colorScheme)
        XauXatSettingsPage(spacing: 0) {
            XauXatSectionTitle("DISPOSITIVO", palette: palette)
            XauXatSettingsCard(palette: palette) {
                XauXatSettingsRow(palette: palette, symbol: "lock", title: "Bloqueio da aplicação")
                XauXatSettingsRow(palette: palette, symbol: "archivebox", title: "Conversas arquivadas")
                XauXatSettingsRow(palette: palette, symbol: "number", title: "PIN dos grupos arquivados")
                    .accessibilityIdentifier("xauxat.settings.archivePIN")
                XauXatSettingsRow(
                    palette: palette,
                    symbol: "person.crop.circle.badge.checkmark",
                    title: "Perfis protegidos",
                    showSeparator: false
                )
            }
            .disabled(true)
            XauXatSettingsFooter {
                Text("O bloqueio e a proteção por PIN estão indisponíveis nesta demonstração.")
            }
        }
        .navigationBarHidden(false)
        .navigationTitle("Privacidade e segurança")
    }
}

private struct XauXatNotificationsView: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = XauXatPalette(colorScheme)
        XauXatSettingsPage(spacing: 0) {
            XauXatSectionTitle("ENTREGA", palette: palette)
            XauXatSettingsCard(palette: palette) {
                XauXatSelectionRow(
                    palette: palette,
                    title: "Desativadas",
                    subtitle: "Sem alertas em segundo plano.",
                    selected: true
                )
                .accessibilityAddTraits(.isSelected)
                XauXatSelectionRow(
                    palette: palette,
                    title: "Imediatas",
                    subtitle: "Notificações cifradas de ponta a ponta.",
                    selected: false
                )
                XauXatSelectionRow(
                    palette: palette,
                    title: "Periódicas",
                    subtitle: "Verificar mensagens a cada 20 minutos.",
                    selected: false,
                    showSeparator: false
                )
            }
            .disabled(true)
            XauXatSettingsFooter {
                Text("A demonstração não regista o dispositivo nem recebe notificações.")
            }
        }
        .navigationBarHidden(false)
        .navigationTitle("Notificações")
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

private struct XauXatAppearanceView: View {
    @Environment(\.colorScheme) private var colorScheme
    @Binding var selection: XauXatThemeMode

    private var palette: XauXatPalette { XauXatPalette(colorScheme) }

    var body: some View {
        XauXatSettingsPage(spacing: 0) {
            XauXatSectionTitle("TEMA", palette: palette)
            HStack(spacing: 8) {
                ForEach(XauXatThemeMode.allCases) { mode in
                    Button { selection = mode } label: {
                        themeCard(mode)
                    }
                    .accessibilityLabel("Tema \(mode.label)")
                    .accessibilityIdentifier("xauxat.settings.theme.\(mode.rawValue)")
                    .accessibilityAddTraits(selection == mode ? .isSelected : [])
                }
            }

            XauXatSettingsFooter {
                Text("A escolha do tema aplica-se a toda a aplicação durante esta sessão.")
            }

            XauXatSectionTitle("ÍCONE DA APLICAÇÃO", palette: palette)
                .padding(.top, 34)
            HStack(spacing: 8) {
                ForEach(XauXatThemeMode.allCases) { mode in
                    iconCard(mode)
                }
            }
            .disabled(true)
            XauXatSettingsFooter {
                Text("A alteração do ícone está indisponível nesta demonstração.")
            }
        }
        .navigationBarHidden(false)
        .navigationTitle("Aspeto")
        .buttonStyle(.plain)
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
                .font(.system(size: 10, weight: .regular))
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
                .font(.system(size: 10, weight: .regular))
                .foregroundStyle(palette.ink)
        }
        .padding(7)
        .background(palette.surface)
        .overlay {
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(
                    mode == .system ? palette.ivory : palette.line,
                    lineWidth: mode == .system ? 2 : 1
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

private struct XauXatHelpDestination: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let palette = XauXatPalette(colorScheme)
        XauXatSettingsPage(spacing: 0) {
            Text("Ajuda do XauXat")
                .font(.system(size: 26, weight: .bold))
                .foregroundStyle(palette.ink)
                .padding(.bottom, 8)
            Text("Explora a interface com conversas de exemplo. Esta versão funciona sem ligação à rede.")
                .font(.system(size: 13))
                .foregroundStyle(palette.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 30)

            XauXatSectionTitle("EXPLORAR A DEMONSTRAÇÃO", palette: palette)
            XauXatSettingsCard(palette: palette) {
                XauXatHelpStep(
                    palette: palette,
                    number: "01",
                    title: "Abre uma conversa",
                    detail: "No separador Conversas, escolhe um dos exemplos."
                )
                XauXatHelpStep(
                    palette: palette,
                    number: "02",
                    title: "Experimenta o tema",
                    detail: "Em Definições, abre Aspeto e escolhe Escuro, Claro ou Sistema."
                )
            }

            XauXatSectionTitle("APOIO E SEGURANÇA", palette: palette)
                .padding(.top, 28)
            XauXatSettingsCard(palette: palette) {
                XauXatSettingsRow(
                    palette: palette,
                    symbol: "bubble.left.and.bubble.right",
                    title: "Contactar o apoio do XauXat",
                    showSeparator: false
                )
                .disabled(true)
            }
        }
        .navigationBarHidden(false)
        .navigationTitle("Apoio do XauXat")
    }
}

private struct XauXatAboutView: View {
    @Environment(\.colorScheme) private var colorScheme

    private func version(_ key: String) -> String {
        Bundle.main.object(forInfoDictionaryKey: key) as? String ?? "—"
    }

    var body: some View {
        let palette = XauXatPalette(colorScheme)
        XauXatSettingsPage(spacing: 0) {
            XauXatAboutAnimatedLogo()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 34)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("XauXat")
            XauXatSettingsCard(palette: palette) {
                XauXatValueRow(
                    palette: palette,
                    title: "Versão da aplicação",
                    value: version("CFBundleShortVersionString")
                )
                XauXatValueRow(
                    palette: palette,
                    title: "Compilação",
                    value: version("CFBundleVersion"),
                    showSeparator: false
                )
            }
        }
        .navigationBarHidden(false)
        .navigationTitle("Acerca do XauXat")
    }
}

private struct XauXatHelpStep: View {
    let palette: XauXatPalette
    let number: String
    let title: LocalizedStringKey
    let detail: LocalizedStringKey

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Text(number)
                .font(.system(size: 12, weight: .bold, design: .default))
                .foregroundStyle(palette.muted)
                .frame(width: 24, alignment: .leading)

            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.system(size: 14, weight: .bold, design: .default))
                    .foregroundStyle(palette.ink)
                Text(detail)
                    .font(.system(size: 12, weight: .regular, design: .default))
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 15)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct XauXatAboutAnimatedLogo: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let accent = XauXatPalette(colorScheme).ivory
        VStack(spacing: 8) {
            XauXatMask(accent: accent, eyeColor: colorScheme == .dark ? .white : accent)
            Text(verbatim: "xauxat")
                .font(.custom("Courier", size: 25).weight(.bold))
                .tracking(2.7)
                .foregroundStyle(accent)
                .offset(x: 2)
        }
    }
}

private struct XauXatSelectionRow: View {
    let palette: XauXatPalette
    let title: LocalizedStringKey
    let subtitle: LocalizedStringKey
    let selected: Bool
    var showSeparator: Bool = true

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 14, weight: .regular, design: .default))
                    .foregroundStyle(palette.ink)
                Text(subtitle)
                    .font(.system(size: 10, weight: .regular, design: .default))
                    .foregroundStyle(palette.muted)
            }
            Spacer(minLength: 12)
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.system(size: 19, weight: .regular))
                .foregroundStyle(selected ? palette.success : palette.faint)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 66)
        .contentShape(Rectangle())
        .overlay(alignment: .bottom) {
            if showSeparator {
                Rectangle().fill(palette.line).frame(height: 1).padding(.leading, 16)
            }
        }
    }
}

private struct XauXatValueRow: View {
    let palette: XauXatPalette
    let title: LocalizedStringKey
    let value: String
    var showSeparator: Bool = true

    var body: some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 14, weight: .regular, design: .default))
                .foregroundStyle(palette.ink)
            Spacer(minLength: 12)
            Text(value)
                .font(.system(size: 12, weight: .bold, design: .default))
                .foregroundStyle(palette.muted)
                .lineLimit(1)
        }
        .padding(.horizontal, 16)
        .frame(minHeight: 59)
        .overlay(alignment: .bottom) {
            if showSeparator {
                Rectangle().fill(palette.line).frame(height: 1).padding(.leading, 16)
            }
        }
    }
}
