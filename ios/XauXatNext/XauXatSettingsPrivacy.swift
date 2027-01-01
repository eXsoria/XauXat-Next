// Adaptado do XauXat 141caa446 (build 368), apps/ios/Shared/Views/XauXatHomeView.swift,
// UserSettings/PrivacySettings.swift e LocalAuth/VaultPINView.swift. Ver ios/LICENSE.reference.
// 2026-12-22 · Os controlos não configuráveis não alteram a proteção do perfil.
import SwiftUI

// XauXat 0.0.1 · 8d263036 · apps/ios/Shared/Views/XauXatHomeView.swift · AGPLv3.
struct XauSettingsPrivacy: View {
    let name: String
    var photo: ProfilePhoto?
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @EnvironmentObject private var profile: XauProfile
    @EnvironmentObject private var directory: XauConversations
    @State private var showHiddenConversations = false
    private var palette: XauXatPalette { XauXatPalette(scheme) }

    var body: some View {
        XauXatSettingsPage(spacing: 0) {
            XauXatSectionTitle("DISPOSITIVO", palette: palette)
            XauXatSettingsCard(palette: palette) {
                NavigationLink {
                    XauSettingsLock()
                        .navigationTitle("Bloqueio da aplicação")
                } label: {
                    XauXatSettingsRow(
                        palette: palette,
                        symbol: "lock.fill",
                        title: "Bloqueio da aplicação",
                        value: profile.biometricsEnabled ? DeviceBiometrics.label : "PIN"
                    )
                }
                .accessibilityIdentifier("account.appLock")
                // XauArchivePage owns the Next authentication challenge and revocable grant.
                NavigationLink(isActive: $showHiddenConversations) {
                    XauArchivePage()
                } label: {
                    XauXatSettingsRow(
                        palette: palette,
                        symbol: "archivebox",
                        title: "Conversas arquivadas"
                    )
                }
                .accessibilityIdentifier("xauxat.settings.archive")
                XauArchivePINRow(groups: directory.groups, palette: palette)
                NavigationLink {
                    XauSettingsIdentities(protectedOnly: true)
                } label: {
                    XauXatSettingsRow(
                        palette: palette,
                        symbol: "person.crop.circle.badge.checkmark",
                        title: "Perfis protegidos",
                        showSeparator: false
                    )
                }
            }

            Text("O XauXat oculta sempre o conteúdo no seletor de aplicações. As definições de segurança ficam neste dispositivo.")
                .font(.system(size: 11, weight: .regular, design: .default))
                .foregroundStyle(palette.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 5)
                .padding(.top, 18)

            if profile.allowsExternalInbox, XauShareInbox.isConfigured, directory.access != nil {
                XauXatSectionTitle("PARTILHA", palette: palette).padding(.top, 26)
                XauXatSettingsCard(palette: palette) {
                    NavigationLink { XauShareSettings(shares: directory.shares) } label: {
                        XauXatSettingsRow(palette: palette, symbol: "square.and.arrow.down",
                                          title: "Partilha de outras apps", showSeparator: false)
                    }
                    .accessibilityIdentifier("account.incomingShares")
                }
            }
        }
        .navigationBarHidden(false)
        .navigationTitle("Privacidade e segurança")
        .buttonStyle(.plain)
        .onChange(of: profile.slotID) { _ in showHiddenConversations = false }
        .onChange(of: scene) { if $0 == .background { showHiddenConversations = false } }
    }
}

private struct XauArchivePINRow: View {
    @ObservedObject var groups: XauGroups
    let palette: XauXatPalette
    @EnvironmentObject private var profile: XauProfile
    @ObservedObject private var plus = XauXatPlusEntitlements.shared

    var body: some View {
        if plus.isAuthorized(for: .hiddenChats) ||
            (groups.owner == profile.slotID && groups.privacy?.archiveStamp != nil) {
            XauGroupArchiveSetting(groups: groups)
        } else {
            NavigationLink {
                XauXatPlusView(plus: plus)
                    .navigationTitle("XauXat Plus")
                    .navigationBarTitleDisplayMode(.inline)
            } label: {
                XauXatSettingsRow(
                    palette: palette,
                    symbol: "number",
                    title: "PIN dos grupos arquivados",
                    value: "Plus"
                )
            }
            .accessibilityIdentifier("xauxat.settings.archivePIN")
        }
    }
}

@MainActor
private struct XauSettingsLock: View {
    // XauXat 0.0.1 · 8d263036 · UserSettings/PrivacySettings.swift · AGPLv3.
    @AppStorage(XauXatPINKeypadSession.shufflePreferenceKey) private var shufflePIN = false
    @State private var unavailable = false
    @State private var modeChange: XauBiometricChange.Mode?
    @State private var changingPIN: XauChangePIN.Mode?
    @State private var duressMode: XauDuressSetup.Mode?
    @ObservedObject private var plus = XauXatPlusEntitlements.shared
    @EnvironmentObject private var profile: XauProfile
    @Environment(\.colorScheme) private var scheme
    private var palette: XauXatPalette { XauXatPalette(scheme) }

    var body: some View {
        XauXatSettingsPage {
            appLock
            if plus.hasAccess {
                XauXatSettingsSection {
                    Toggle("Baralhar o teclado do PIN", isOn: $shufflePIN)
                        .xauXatSettingsField()
                        .accessibilityIdentifier("xauxat.settings.shufflePIN")
                } footer: {
                    Text("Os algarismos aparecem por uma ordem aleatória sempre que introduzes o PIN de desbloqueio.")
                }
            }

            XauVaultLockSection()
            XauXatSettingsSection {
                lockOption("Apagar todos os dados do XauXat neste dispositivo")
            } header: { Text("Após 3 PINs incorretos") } footer: {
                Text("Após três PINs incorretos, tens de esperar uma hora para voltar a tentar. Os dados são preservados.")
            }
            XauXatSettingsSection {
                lockOption("Permitir partilha com o bloqueio da aplicação ativo")
            } header: { Text("Partilhar de outras aplicações") }
            if !profile.isAlternate {
                XauXatSettingsSection {
                    if profile.hasAlternate {
                        Button("Alterar PIN de disfarce") { changingPIN = .changeAlternate }
                            .buttonStyle(XauXatSettingsActionStyle())
                            .disabled(profile.busy || profile.slotID == nil || profile.duressEnabled)
                            .accessibilityIdentifier("appLock.alternate.change")
                        XauXatSettingsDivider()
                        Button(profile.alternatePaused ? "Reativar perfil de disfarce" : "Pausar perfil de disfarce") {
                            changingPIN = profile.alternatePaused ? .resumeAlternate : .pauseAlternate
                        }
                        .buttonStyle(XauXatSettingsActionStyle())
                        .disabled(profile.busy || profile.slotID == nil || profile.duressEnabled)
                        .accessibilityIdentifier("appLock.alternate.pause")
                    } else {
                        Button("Configurar PIN de disfarce") { changingPIN = .createAlternate }
                        .buttonStyle(XauXatSettingsActionStyle())
                        .disabled(profile.busy || !profile.canCreateAlternate)
                        .accessibilityIdentifier("appLock.alternate.setup")
                    }
                } header: { Text("Ambiente alternativo") } footer: {
                    if profile.biometricsEnabled {
                        Text("Escolhe o modo PIN antes de criares o perfil de disfarce.")
                    } else if profile.duressEnabled {
                        Text("Desativa o PIN de coação antes de alterar os PINs ou pôr o disfarce em pausa.")
                    } else if profile.alternatePaused {
                        Text("O perfil de disfarce está em pausa. Os dados mantêm-se guardados. Só o PIN da aplicação permite entrar.")
                    } else if !profile.hasAlternate && PersonalVault.Plan.current != .plus {
                        Text("O ambiente alternativo faz parte do XauXat Plus.")
                    } else {
                        Text("O PIN de disfarce abre um perfil separado. A biometria fica desativada. As notificações e a partilha de outras apps continuam associadas ao perfil principal.")
                    }
                }
                duressOptions
            }
        }
        .navigationBarHidden(false)
        .navigationTitle("Bloqueio da aplicação")
        .sheet(item: $modeChange) { mode in
            XauBiometricChange(profile: profile, mode: mode)
        }
        .sheet(item: $changingPIN) { mode in
            if let owner = profile.slotID, !profile.isAlternate {
                XauChangePIN(profile: profile, owner: owner, mode: mode).id(owner)
            }
        }
        .sheet(item: $duressMode) { mode in
            if let owner = profile.slotID, !profile.isAlternate {
                XauDuressSetup(profile: profile, owner: owner, mode: mode)
                    .id(profile.identityGeneration)
            }
        }
        .xauUnavailable($unavailable)
    }

    private var duressOptions: some View {
        XauXatSettingsSection {
            Button(profile.duressEnabled ? "Alterar PIN de coação" : "Ativar PIN de coação") {
                duressMode = profile.duressEnabled ? .change : .enable
            }
            .buttonStyle(XauXatSettingsActionStyle())
            .disabled(!profile.hasAlternate || profile.alternatePaused || profile.busy ||
                      !plus.isAuthorized(for: .duressPIN))
            .accessibilityIdentifier("appLock.duress.setup")
            if profile.duressEnabled {
                XauXatSettingsDivider()
                Button("Desativar PIN de coação") { duressMode = .disable }
                    .buttonStyle(XauXatSettingsActionStyle())
                    .disabled(profile.busy)
                    .accessibilityIdentifier("appLock.duress.disable")
            }
        } header: { Text("PIN de coação") } footer: {
            if profile.duressEnabled {
                Text("Ativo. No desbloqueio da app, este PIN elimina a conta principal deste iPhone e promove o disfarce sem nova confirmação. A proteção mantém-se se o plano mudar. Desativa-a aqui para voltar a alterar PINs, criar ou proteger identidades principais ou configurar notificações e partilha.")
            } else if !plus.isAuthorized(for: .duressPIN) {
                Text("A ativação do PIN de coação faz parte do XauXat Plus.")
            } else if !profile.hasAlternate || profile.alternatePaused {
                Text("Para ativar esta opção, escolhe o modo PIN e configura ou reativa o perfil de disfarce acima.")
            } else {
                Text("Desativado. Este PIN é separado do bloqueio por três tentativas incorretas.")
            }
        }
    }

    private var appLock: some View {
        XauXatSettingsSection {
            lockOption("Ativar bloqueio", active: true)
            XauXatSettingsDivider()
            HStack {
                Text("Modo de bloqueio")
                Spacer()
                // A menu choice requests authentication. Only the verified profile
                // can change the selected mode or enable biometric unlock.
                Picker("Modo de bloqueio", selection: Binding(
                    get: { profile.biometricsEnabled },
                    set: { enabled in
                        guard enabled != profile.biometricsEnabled, !profile.hasAlternate else { return }
                        modeChange = enabled ? .biometric : .pin
                    }
                )) {
                    Text("PIN").tag(false)
                    Text(DeviceBiometrics.label).tag(true)
                        .accessibilityIdentifier("appLock.biometric")
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .accessibilityIdentifier("appLock.mode")
            }
            .xauXatSettingsField()
            .disabled(profile.hasAlternate || profile.busy || modeChange != nil)
            XauXatSettingsDivider()
            lockChoice("Bloquear após", value: "Imediatamente")
            if !profile.isAlternate {
                XauXatSettingsDivider()
                Button("Alterar PIN") { changingPIN = .app }
                .buttonStyle(XauXatSettingsActionStyle())
                .disabled(profile.busy || profile.slotID == nil || profile.duressEnabled)
                .accessibilityIdentifier("xauxat.settings.changeAppPIN")
            }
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

// XauXat 0.0.1 · 8d263036 · apps/ios/Shared/Views/XauXatHomeView.swift · AGPLv3.
@MainActor
struct XauSettingsNotifications: View {
    @ObservedObject var push: XauNotifications
    @Environment(\.colorScheme) private var scheme

    private var state: String {
        guard push.available else { return "As notificações push estão indisponíveis nesta versão." }
        if push.mode == .off {
            if let status = push.status, status.state != .off {
                return "A remoção do registo no servidor ainda está pendente."
            }
            return "Abre o XauXat para receber mensagens."
        }
        guard let status = push.status else { return "A ativação ainda não foi confirmada." }
        switch status.state {
        case .registering: return "O servidor está a registar o dispositivo."
        case .verifying: return "A aguardar a verificação da Apple. Mantém o XauXat aberto e desbloqueado."
        case .active where status.mode == push.mode:
            if push.mode == .instant && status.subscriptions == 0 {
                return "Dispositivo registado. Ainda não há conversas com notificações confirmadas."
            }
            return push.mode == .instant
                ? "Notificações instantâneas · Conversas confirmadas no servidor · \(status.subscriptions)"
                : "Registo periódico ativo. Abre o XauXat para sincronizar as mensagens."
        case .deleting: return "A remover o registo anterior."
        case .invalid: return "O registo expirou. Repete a verificação."
        default: return "A alteração ainda não foi confirmada."
        }
    }

    private var palette: XauXatPalette { XauXatPalette(scheme) }

    private var needsAttention: Bool {
        push.message != nil || push.contactIssue || push.denied ||
        push.status?.unconfirmed == true || push.status?.state == .invalid
    }

    var body: some View {
        XauXatSettingsPage(spacing: 0) {
            XauXatSectionTitle("ENTREGA", palette: palette)
            XauNotificationChoices(mode: push.mode, available: push.available, choose: push.choose)
                .disabled(push.busy || !push.available)

            Text("As notificações estão desligadas por predefinição. Ativá-las usa o serviço de notificações da Apple. O conteúdo das mensagens continua cifrado.")
                .font(.system(size: 11, weight: .regular, design: .default))
                .foregroundStyle(palette.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 5)
                .padding(.top, 18)

            Text(verbatim: push.message ?? state)
                .font(.system(size: 11, weight: .regular, design: .default))
                .foregroundStyle(needsAttention ? palette.danger : palette.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 5)
                .padding(.top, 10)
                .accessibilityIdentifier("notifications.status")

            if push.status?.unconfirmed == true {
                Text("Não foi possível confirmar a remoção no servidor.")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.danger)
                    .padding(.horizontal, 5)
                    .padding(.top, 10)
                    .accessibilityIdentifier("notifications.unconfirmed")
            }
            if push.contactIssue {
                Text("Há conversas com a atualização das notificações pendente. Tenta novamente com o Tor ligado.")
                    .font(.system(size: 11))
                    .foregroundStyle(palette.danger)
                    .padding(.horizontal, 5)
                    .padding(.top, 10)
            }
            if push.denied, let url = URL(string: UIApplication.openSettingsURLString) {
                Button("Abrir Definições do iOS") { UIApplication.shared.open(url) }
                    .padding(.horizontal, 5)
                    .padding(.top, 10)
            }
            if push.available && (push.mode != .off || push.message != nil || push.contactIssue ||
                                  push.status?.state == .deleting) {
                Button(push.mode == .off ? "Tentar novamente" : "Repetir verificação", action: push.retry)
                    .padding(.horizontal, 5)
                    .padding(.top, 10)
                    .disabled(push.busy)
                    .accessibilityIdentifier("notifications.retry")
            }

            Text("As mensagens só são sincronizadas com a aplicação aberta e desbloqueada.")
                .font(.system(size: 11, weight: .regular, design: .default))
                .foregroundStyle(palette.muted)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 5)
                .padding(.top, 10)
        }
        .navigationBarHidden(false)
        .navigationTitle("Notificações")
        .buttonStyle(.plain)
        .overlay {
            if push.busy {
                ProgressView()
                    .tint(palette.ivory)
                    .accessibilityLabel("A atualizar…")
                    .allowsHitTesting(false)
            }
        }
    }
}
