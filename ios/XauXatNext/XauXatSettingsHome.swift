// Adaptado do XauXat 141caa446 (build 368), apps/ios/Shared/Views/XauXatHomeView.swift.
// 2026-12-22 · Perfil local, proteção e ligação do Next. Ver ios/NOTICE.md e LICENSE.reference.
import SwiftUI

@MainActor
struct XauXatSettingsHome: View {
    let name: String
    @ObservedObject var directory: XauConversations
    @Binding var theme: XauXatThemeMode
    let lock: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    private var palette: XauXatPalette { XauXatPalette(colorScheme) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 14) {
                    XauXatAvatar(name: name, size: 64)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(verbatim: name)
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(palette.ink)
                            .lineLimit(2)
                        Text("O meu perfil")
                            .font(.system(size: 13))
                            .foregroundStyle(palette.muted)
                    }
                    Spacer()
                }
                .padding(16)
                .background(palette.surface)
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .accessibilityElement(children: .combine)
                .privacySensitive()

                XauXatSectionTitle("APLICAÇÃO", palette: palette)
                    .padding(.top, 26)
                XauXatSettingsCard(palette: palette) {
                    Button(action: lock) {
                        XauXatSettingsRow(palette: palette, symbol: "lock", title: "Trancar o XauXat")
                    }
                    .accessibilityIdentifier("settings.lock")
                    NavigationLink {
                        XauXatAppearanceView(selection: $theme)
                    } label: {
                        XauXatSettingsRow(palette: palette, symbol: "paintpalette",
                                          title: "Aspeto", value: theme.label, showSeparator: false)
                    }
                    .accessibilityIdentifier("xauxat.settings.appearance")
                }

                XauXatSectionTitle("LIGAÇÃO", palette: palette)
                    .padding(.top, 26)
                XauXatSettingsCard(palette: palette) {
                    HStack(spacing: 14) {
                        Image(systemName: "network").frame(width: 24).accessibilityHidden(true)
                        Text("Tor").font(.system(size: 14))
                        Spacer()
                        Text(directory.connected ? "Ligado" : "Sem ligação")
                            .font(.caption)
                            .foregroundStyle(directory.connected ? palette.success : palette.muted)
                    }
                    .foregroundStyle(palette.ink)
                    .padding(.horizontal, 16)
                    .frame(minHeight: 59)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("settings.tor")
                }

                if let access = directory.access {
                    XauXatSectionTitle("ACERCA DO XAUXAT", palette: palette)
                        .padding(.top, 26)
                    XauXatSettingsCard(palette: palette) {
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
            }
            .padding(.horizontal, 22)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
        .buttonStyle(.plain)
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

struct XauXatAppearanceView: View {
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

}
