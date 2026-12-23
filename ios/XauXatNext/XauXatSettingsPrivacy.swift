// Adaptado do XauXat 141caa446 (build 368), apps/ios/Shared/Views/XauXatHomeView.swift,
// UserSettings/PrivacySettings.swift e LocalAuth/VaultPINView.swift. Ver ios/LICENSE.reference.
// 2026-12-22 · Os controlos não configuráveis não alteram a proteção do perfil.
import SwiftUI

struct XauSettingsPrivacy: View {
    let name: String
    var photo: ProfilePhoto?
    @Environment(\.colorScheme) private var scheme
    @State private var unavailable = false
    @EnvironmentObject private var profile: XauProfile
    private var palette: XauXatPalette { XauXatPalette(scheme) }

    var body: some View {
        XauXatSettingsPage(spacing: 0) {
            XauXatSectionTitle("DISPOSITIVO", palette: palette)
            XauXatSettingsCard(palette: palette) {
                NavigationLink { XauSettingsLock() } label: {
                    XauXatSettingsRow(palette: palette, symbol: "lock.fill",
                                      title: "Bloqueio da aplicação",
                                      value: profile.biometricsEnabled ? DeviceBiometrics.label : "PIN")
                }
                .accessibilityIdentifier("account.appLock")
                NavigationLink { XauArchivePage() } label: {
                    XauXatSettingsRow(palette: palette, symbol: "archivebox", title: "Conversas arquivadas")
                }
                .accessibilityIdentifier("xauxat.settings.archive")
                Button { unavailable = true } label: {
                    XauXatSettingsRow(palette: palette, symbol: "number", title: "PIN dos grupos arquivados")
                }
                .accessibilityIdentifier("xauxat.settings.archivePIN")
                NavigationLink { XauSettingsIdentities(name: name, photo: photo, protectedOnly: true) } label: {
                    XauXatSettingsRow(palette: palette, symbol: "person.crop.circle.badge.checkmark",
                                      title: "Perfis protegidos", showSeparator: false)
                }
            }
            XauXatSettingsFooter {
                Text("As definições de segurança ficam neste dispositivo.")
            }
        }
        .navigationBarHidden(false)
        .navigationTitle("Privacidade e segurança")
        .buttonStyle(.plain)
        .xauUnavailable($unavailable)
    }
}

private struct XauSettingsLock: View {
    @State private var unavailable = false
    @State private var modeChange: XauBiometricChange.Mode?
    @EnvironmentObject private var profile: XauProfile
    @Environment(\.colorScheme) private var scheme
    private var palette: XauXatPalette { XauXatPalette(scheme) }

    var body: some View {
        XauXatSettingsPage {
            appLock
            XauXatSettingsSection {
                Button("Bloqueio do cofre") { unavailable = true }
                    .buttonStyle(XauXatSettingsActionStyle())
            } header: { Text("Cofre") }
            XauXatSettingsSection {
                lockOption("Apagar todos os dados do XauXat neste dispositivo")
            } header: { Text("Após 3 PINs incorretos") } footer: {
                Text("Após três PINs incorretos, tens de esperar uma hora para voltar a tentar. Os dados são preservados.")
            }
            XauXatSettingsSection {
                lockOption("Permitir partilha com o bloqueio da aplicação ativo")
            } header: { Text("Partilhar de outras aplicações") }
            XauXatSettingsSection {
                Button("Configurar PIN alternativo") { unavailable = true }
                    .buttonStyle(XauXatSettingsActionStyle())
            } header: { Text("Ambiente alternativo") }
            XauXatSettingsSection {
                lockOption("Ativar PIN de coação")
            } header: { Text("PIN de coação") }
        }
        .navigationBarHidden(false)
        .navigationTitle("Bloqueio da aplicação")
        .sheet(item: $modeChange) { mode in
            XauBiometricChange(profile: profile, mode: mode)
        }
        .xauUnavailable($unavailable)
    }

    private var appLock: some View {
        XauXatSettingsSection {
            lockOption("Ativar bloqueio", active: true)
            XauXatSettingsDivider()
            Menu {
                Button {
                    if profile.biometricsEnabled { modeChange = .pin }
                } label: {
                    if !profile.biometricsEnabled { Label("PIN", systemImage: "checkmark") }
                    else { Text("PIN") }
                }
                Button {
                    if !profile.biometricsEnabled { modeChange = .biometric }
                } label: {
                    if profile.biometricsEnabled { Label(DeviceBiometrics.label, systemImage: "checkmark") }
                    else { Text(DeviceBiometrics.label) }
                }
                .accessibilityIdentifier("appLock.biometric")
            } label: {
                HStack {
                    Text("Modo de bloqueio")
                    Spacer()
                    Text(profile.biometricsEnabled ? DeviceBiometrics.label : "PIN").foregroundStyle(palette.ivory)
                    Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(palette.muted)
                }
            }
            .buttonStyle(XauXatSettingsActionStyle())
            .accessibilityIdentifier("appLock.mode")
            XauXatSettingsDivider()
            lockChoice("Bloquear após", value: "Imediatamente")
            XauXatSettingsDivider()
            Button("Alterar PIN") { unavailable = true }
                .buttonStyle(XauXatSettingsActionStyle())
                .accessibilityIdentifier("xauxat.settings.changeAppPIN")
        } footer: {
            if profile.biometricsEnabled {
                Text("Podes usar a biometria ou o PIN da aplicação ao regressar do segundo plano.")
            } else {
                Text("O PIN da aplicação é necessário ao regressar do segundo plano.")
            }
        }
    }

    // Render the actual fixed state. Never toggle a security switch optimistically.
    private func lockOption(_ title: LocalizedStringKey, active: Bool = false) -> some View {
        Button { unavailable = true } label: {
            Toggle(title, isOn: .constant(active))
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .buttonStyle(XauXatSettingsActionStyle())
        .accessibilityLabel(Text(title))
        .accessibilityValue(active ? "Ativado" : "Desativado")
    }

    private func lockChoice(_ title: LocalizedStringKey, value: LocalizedStringKey) -> some View {
        Button { unavailable = true } label: {
            HStack {
                Text(title)
                Spacer()
                Text(value).foregroundStyle(palette.ivory)
                Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(palette.muted)
            }
        }
        .buttonStyle(XauXatSettingsActionStyle())
    }
}

struct XauSettingsNotifications: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        XauXatSettingsPage(spacing: 0) {
            XauXatSectionTitle("ENTREGA", palette: XauXatPalette(scheme))
            XauNotificationChoices(off: true)
            VStack(alignment: .leading, spacing: 10) {
                Text("As notificações estão desativadas por predefinição. A ativação utiliza o serviço de notificações push da Apple, mesmo com o conteúdo das mensagens cifrado.")
                Text("As notificações estão desativadas. Abre o XauXat para receber mensagens.")
            }
            .font(.system(size: 11))
            .foregroundStyle(XauXatPalette(scheme).muted)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 5)
            .padding(.top, 18)
        }
        .navigationBarHidden(false)
        .navigationTitle("Notificações")
    }
}
