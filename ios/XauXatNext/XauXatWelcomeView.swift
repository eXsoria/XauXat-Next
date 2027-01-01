// Adaptado do onboarding em apps/ios/Shared/Views/XauXatHomeView.swift,
// eXsoria/XauXat 141caa446 (build 368). Ver ios/NOTICE.md e LICENSE.reference.
// 2026-12-22 · Perfil, PIN e aceitação por versão ligados ao motor do Next.
import SafariServices
import SwiftUI

@MainActor
struct XauXatWelcomeView: View {
    @ObservedObject var profile: XauProfile
    let access: PairedAccess?
    private enum Field { case displayName, pin }
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase
    @State private var step = 0
    @State private var displayName = ""
    @State private var pin = ""
    @State private var document: AgreementDocument?
    @State private var notifications: XauPushMode = .off
    @State private var ageConfirmed = false
    @FocusState private var focusedField: Field?
    private var palette: XauXatPalette { XauXatPalette(colorScheme) }
    private var compactName: String { ProfileName.editing(displayName) }
    private var validName: Bool { ProfileName.valid(compactName) }
    private var validPIN: Bool { pin.count == 6 }
    private var unlocking: Bool { profile.stage == .unlock }
    private var waiting: Bool { unlocking && profile.pinStatus.blocked }
    private var offerBiometrics: Bool { scenePhase == .active && profile.canUseBiometrics }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                if profile.stage == .create && !profile.transferPending { onboardingHeader }
                switch profile.stage {
                case .checking:
                    ProgressView()
                case .unavailable:
                    Text("Não foi possível aceder ao perfil.").padding()
                    Button("Tentar novamente") { Task { await profile.load() } }
                case .approve:
                    notificationsStep(geometry)
                case .unlock:
                    if let receipt = profile.savedTransfer {
                        XauSavedTransfer(profile: profile, receipt: receipt)
                    } else {
                        ScrollView {
                            pinStep(geometry).frame(minHeight: geometry.size.height)
                        }
                        .task(id: scenePhase == .active && !profile.busy ? waiting : nil) {
                            if scenePhase == .active && !profile.busy { await profile.watchPIN() }
                        }
                        .onAppear { if offerBiometrics { unlockBiometrically(automatic: true) } }
                        .onChange(of: offerBiometrics) { available in
                            if available { unlockBiometrically(automatic: true) }
                        }
                    }
                case .create:
                    // The original has no account transfer. Only an install that
                    // was already interrupted mid-restore may finish it.
                    if profile.transferPending {
                        XauReceiveTransfer(profile: profile) {}
                    } else if step == 3 {
                        notificationsStep(geometry)
                    } else {
                        ScrollView {
                            Group {
                                switch step {
                                case 0: welcomeStep(geometry)
                                case 1: nameStep(geometry)
                                default: pinStep(geometry)
                                }
                            }
                            .frame(minHeight: max(0, geometry.size.height - 58))
                        }
                        .id(step)
                    }
                }
            }
            .disabled(profile.busy)
            .frame(maxWidth: 440, maxHeight: .infinity)
            .frame(maxWidth: .infinity)
        }
        .background(palette.background.ignoresSafeArea())
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Concluído") { focusedField = nil }
            }
        }
        .sheet(item: $document) { AgreementPage(url: $0.url) }
        .task { await profile.load() }
        .onChange(of: scenePhase) { phase in
            if phase == .background {
                focusedField = nil
                pin = ""
                ageConfirmed = false
                notifications = .off
                if step == 3 { step = 2 }
            }
        }
        .alert("XauXat", isPresented: Binding(
            get: { profile.warning != nil }, set: { if !$0 { profile.warning = nil } }
        )) {
            Button("OK", role: .cancel) { profile.warning = nil }
        } message: { Text(profile.warning ?? "") }
    }

    private var onboardingHeader: some View {
        ZStack {
            HStack {
                if step > 0 && !profile.busy {
                    Button {
                        focusedField = nil
                        if step == 2 { pin = "" }
                        step -= 1
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "arrow.left")
                                .font(.system(size: 14, weight: .medium))
                            Text("Voltar")
                                .font(.system(size: 12, weight: .regular, design: .default))
                        }
                        .foregroundStyle(palette.muted)
                        .frame(minWidth: 82, minHeight: 44, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Voltar")
                } else {
                    Color.clear.frame(width: 82, height: 44)
                }

                Spacer()
            }

            HStack(spacing: 6) {
                ForEach(0..<4, id: \.self) { index in
                    Capsule(style: .continuous)
                        .fill(index == step ? palette.ink : palette.line)
                        .frame(width: index == step ? 18 : 5, height: 5)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Passo \(step + 1) de 4")
        }
        .frame(height: 58)
        .padding(.horizontal, 22)
    }

    private func welcomeStep(_ geometry: GeometryProxy) -> some View {
        let compact = geometry.size.height < 700

        return VStack(spacing: 0) {
            Spacer()
                .frame(height: compact ? 42 : 72)

            VStack(spacing: 14) {
                Image("xauxat-mask")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .foregroundStyle(colorScheme == .dark ? palette.ivory : palette.ink)
                    .frame(width: compact ? 96 : 112,
                           height: compact ? 76 : 88)
                    .accessibilityHidden(true)

                Text(verbatim: "xauxat")
                    .font(.custom("Courier", size: compact ? 24 : 27).weight(.bold))
                    .tracking(2.7)
                    .foregroundStyle(colorScheme == .dark ? palette.ivory : palette.ink)
                    .offset(x: 2)
                    .accessibilityLabel("XauXat")
            }
            .frame(maxWidth: .infinity, alignment: .center)

            Text("Este é o ***teu*** espaço.")
                .font(.system(size: compact ? 21 : 23, weight: .medium))
                .foregroundStyle(palette.ink)
                .padding(.top, compact ? 38 : 50)

            Text("Sem número de telefone.\nSem e-mail.\nSem identidade global.")
                .font(.system(size: compact ? 13 : 14, weight: .regular, design: .default))
                .lineSpacing(compact ? 7 : 9)
                .multilineTextAlignment(.center)
                .foregroundStyle(palette.muted)
                .padding(.top, compact ? 20 : 26)

            Spacer(minLength: 26)

            VStack(spacing: compact ? 14 : 16) {
                Text("PRIVACIDADE POR PREDEFINIÇÃO")
                    .font(.system(size: 10, weight: .semibold, design: .default))
                    .tracking(1.2)
                    .foregroundStyle(palette.muted)

                XauXatPrimaryButton(label: "CONTINUAR EM PRIVADO", enabled: true, compactLabel: true) {
                    step = 1
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        focusedField = .displayName
                    }
                }
                .accessibilityIdentifier("onboarding.start")
            }
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 71)
    }

    private func nameStep(_ geometry: GeometryProxy) -> some View {
        let compact = geometry.size.height < 700

        return VStack(spacing: 0) {
            Spacer()
                .frame(height: compact ? 48 : 78)

            Text("Como queres que\n***te*** chamem?")
                .font(.system(size: compact ? 24 : 27, weight: .medium))
                .foregroundStyle(palette.ink)
                .multilineTextAlignment(.center)

            TextField("Nome a apresentar", text: $displayName)
                .textInputAutocapitalization(.words)
                .autocorrectionDisabled()
                .focused($focusedField, equals: .displayName)
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(palette.ink)
                .tint(palette.ink)
                .padding(.horizontal, 18)
                .frame(height: compact ? 54 : 58)
                .background(
                    palette.surface.opacity(0.55),
                    in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(
                            validName || displayName.isEmpty
                                ? palette.line
                                : palette.danger,
                            lineWidth: 1
                        )
                }
                .padding(.top, compact ? 30 : 38)
                .submitLabel(.continue)
                .onSubmit {
                    if validName {
                        advanceToPIN()
                    }
                }
                .accessibilityLabel("Nome a apresentar")
                .accessibilityIdentifier("onboarding.name")

            Text(
                validName || displayName.isEmpty
                    ? String(localized: "Este nome não te identifica.")
                    : String(localized: "Escolhe um nome apenas com carateres válidos.")
            )
                .font(.system(size: compact ? 12 : 13, weight: .regular))
                .lineSpacing(4)
                .multilineTextAlignment(.center)
                .foregroundStyle(
                    validName || displayName.isEmpty
                        ? palette.muted
                        : palette.danger
                )
                .padding(.top, compact ? 20 : 24)

            Spacer(minLength: 24)

            XauXatPrimaryButton(
                label: "Continuar",
                enabled: validName,
                action: advanceToPIN
            )
            .accessibilityIdentifier("onboarding.continue")
        }
        .padding(.horizontal, 22)
        .padding(.bottom, focusedField == nil ? 71 : 14)
    }

    private func pinStep(_ geometry: GeometryProxy) -> some View {
        let compact = geometry.size.height < 700

        return VStack(spacing: 0) {
            Text(unlocking ? "Introduz o teu PIN" : "Cria o ***teu*** PIN")
                .font(.system(size: compact ? 24 : 27, weight: .medium))
                .foregroundStyle(palette.ink)
                .padding(.top, compact ? 48 : 78)

            Group {
                if unlocking, let message = profile.pinStatus.message {
                    Text(verbatim: message)
                        .foregroundStyle(palette.danger)
                        .monospacedDigit()
                        .accessibilityIdentifier("profile.pinStatus")
                } else {
                    Text("Este PIN protege o teu **xauxat**\nneste dispositivo.")
                        .foregroundStyle(palette.muted)
                }
            }
            .font(.system(size: compact ? 13 : 14, weight: .regular))
            .multilineTextAlignment(.center)
            .padding(.top, compact ? 24 : 44)

            ZStack {
                HStack(spacing: compact ? 16 : 20) {
                    ForEach(0..<6, id: \.self) { index in
                        Circle()
                            .fill(index < pin.count ? palette.ivory : Color.clear)
                            .overlay {
                                Circle().stroke(palette.ivory, lineWidth: 1)
                            }
                            .frame(width: 21, height: 21)
                    }
                }
                .accessibilityHidden(true)

                SecureField("", text: Binding(get: { pin }, set: { pin = Self.onboardingPIN($0) }))
                    .keyboardType(.numberPad)
                    .disabled(waiting)
                    .focused($focusedField, equals: .pin)
                    .foregroundColor(.clear)
                    .tint(.clear)
                    .frame(height: 44)
                    .accessibilityLabel("PIN de seis dígitos")
                    .accessibilityIdentifier(unlocking ? "profile.pin" : "onboarding.pin")
            }
            .contentShape(Rectangle())
            .onTapGesture { if !waiting { focusedField = .pin } }
            .padding(.top, compact ? 29 : 61)

            if unlocking, profile.biometricsEnabled && !waiting {
                if profile.pinStatus == .ready {
                    Button("Usar \(DeviceBiometrics.label)") { unlockBiometrically(automatic: false) }
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(palette.ink)
                        .frame(minHeight: 44)
                        .accessibilityIdentifier("profile.biometric")
                } else {
                    Text("Confirma o PIN para voltar a usar a biometria.")
                        .font(.footnote)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(palette.muted)
                        .padding(.top, 14)
                }
            }

            VStack(spacing: 0) {
                Image(systemName: "lock")
                    .font(.system(size: 22, weight: .light))
                    .foregroundStyle(palette.ink)

                VStack(spacing: 5) {
                    Text("O teu PIN é da tua responsabilidade.")
                        .font(.system(size: compact ? 12 : 13, weight: .semibold))

                    Text("Nunca sai do teu dispositivo.")
                        .font(.system(size: compact ? 12 : 13, weight: .regular))

                    Text("Não o podemos recuperar.")
                        .font(.system(size: compact ? 12 : 13, weight: .regular))
                }
                .multilineTextAlignment(.center)
                .foregroundStyle(palette.muted)
                .padding(.top, compact ? 10 : 14)
            }
            .padding(.top, compact ? 31 : 48)

            Spacer(minLength: 18)

            XauXatPrimaryButton(
                label: unlocking ? "Desbloquear" : "Continuar",
                enabled: validPIN && !waiting,
                action: unlocking ? submit : advanceToNotifications
            )
            .accessibilityIdentifier(unlocking ? "profile.unlock" : "onboarding.pinContinue")

        }
        .padding(.horizontal, 22)
        .padding(.bottom, focusedField == nil ? 71 : 14)
        .onAppear { if unlocking && !waiting && !profile.biometricsEnabled { focusedField = .pin } }
        .onChange(of: waiting) { blocked in
            if blocked {
                focusedField = nil
                pin = ""
            } else if unlocking, scenePhase == .active {
                focusedField = .pin
            }
        }
    }

    private func notificationsStep(_ geometry: GeometryProxy) -> some View {
        let renewal = profile.stage == .approve
        return ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                if !renewal {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Escolhe as notificações")
                            .font(.system(size: 27, weight: .bold))
                            .foregroundStyle(palette.ink)
                        Text("Decide quando o XauXat te deve avisar de novas mensagens.")
                            .font(.system(size: 15))
                            .foregroundStyle(palette.muted)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    XauNotificationChoices(mode: notifications, available: access?.notifications != nil,
                                           onboarding: true) { notifications = $0 }
                    Text(access?.notifications == nil
                         ? "As notificações push estão indisponíveis nesta versão."
                         : "Depois de concluíres o registo, o iOS pede permissão se escolheres notificações. Podes mudar a opção nas Definições.")
                        .font(.system(size: 13))
                        .foregroundStyle(palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let access {
                    agreement(access)
                }
                XauXatPrimaryButton(
                    label: access == nil ? "Concluir" : "Aceitar os termos e concluir",
                    enabled: (access == nil || ageConfirmed) && !profile.busy,
                    action: submit
                )
                .accessibilityIdentifier("onboarding.finish")
            }
            .padding(.horizontal, 22)
            .padding(.top, geometry.size.height < 700 ? 24 : 48)
            .padding(.bottom, 32)
        }
    }

    private func agreement(_ access: PairedAccess) -> some View {
        return VStack(alignment: .leading, spacing: 12) {
            Text("Rede SimpleX").font(.headline)
            Text("O XauXat é uma aplicação independente para utilizar a rede SimpleX através do Tor.")
            if access.fileTransfersEnabled {
                Text("As fotografias e os ficheiros também são enviados através do Tor, pelos servidores de ficheiros da rede SimpleX.")
            }
            if access.operatorName != nil {
                Text("Servidores geridos por SimpleX Chat Ltd")
            } else {
                ForEach(access.destinations, id: \.self) { Text(verbatim: $0).font(.caption.monospaced()) }
            }
            Button("Condições de utilização") { document = AgreementDocument(url: access.terms) }
            Button("Código desta versão") { document = AgreementDocument(url: access.source) }
            Toggle("Tenho 13 anos ou mais e autorização parental quando exigida.", isOn: $ageConfirmed)
                .accessibilityIdentifier("onboarding.age")
        }
        .font(.subheadline)
        .foregroundStyle(palette.ink)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func unlockBiometrically(automatic: Bool) {
        guard offerBiometrics, !automatic || pin.isEmpty else { return }
        if !automatic {
            pin = ""
            focusedField = nil
        }
        Task { @MainActor in
            guard offerBiometrics, !automatic || pin.isEmpty else { return }
            await profile.biometricUnlock(access: access, automatic: automatic)
        }
    }

    private func submit() {
        guard scenePhase == .active, !profile.busy, !waiting else { return }
        let credential = pin
        let selection = notifications
        let accepted = ageConfirmed && (profile.stage == .approve || step == 3)
        pin = ""
        focusedField = nil
        Task { @MainActor in
            guard scenePhase == .active else { return }
            await profile.submit(displayName: compactName, pin: credential, access: access, agreed: accepted,
                                 notifications: selection)
            if profile.stage == .create, profile.name == nil { step = 2 }
            if unlocking, !waiting, profile.name == nil, profile.savedTransfer == nil,
               scenePhase == .active { focusedField = .pin }
        }
    }

    private static func onboardingPIN(_ input: String) -> String {
        // The unlock keypad emits ASCII even when the setup keyboard uses local digits.
        input.unicodeScalars.lazy.compactMap { scalar -> String? in
            guard scalar.properties.numericType == .decimal,
                  let digit = scalar.properties.numericValue else { return nil }
            return String(Int(digit))
        }.prefix(6).joined()
    }

    private func advanceToNotifications() {
        guard validName, validPIN else { return }
        focusedField = nil
        step = 3
    }

    private func advanceToPIN() {
        focusedField = nil
        step = 2
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            focusedField = .pin
        }
    }
}

struct XauNotificationChoices: View {
    @Environment(\.colorScheme) private var scheme
    @State private var proposed: XauPushMode?
    let mode: XauPushMode
    let available: Bool
    var onboarding = false
    let choose: (XauPushMode) -> Void

    var body: some View {
        let palette = XauXatPalette(scheme)
        XauXatSettingsCard(palette: palette) {
            if !onboarding { offRow(palette, last: false) }
            Button { proposed = .instant } label: {
                NotificationRow(palette: palette, title: "Instantâneas", subtitle: "Ao receber cada mensagem",
                                selected: mode == .instant)
            }
            .disabled(!available)
            .accessibilityAddTraits(mode == .instant ? .isSelected : [])
            .accessibilityIdentifier("notifications.instant")
            Button { proposed = .periodic } label: {
                NotificationRow(palette: palette, title: "Periódicas", subtitle: "A intervalos regulares",
                                selected: mode == .periodic, showSeparator: onboarding)
            }
            .disabled(!available)
            .accessibilityAddTraits(mode == .periodic ? .isSelected : [])
            .accessibilityIdentifier("notifications.periodic")
            if onboarding { offRow(palette, last: true) }
        }
        .buttonStyle(.plain)
        .sheet(isPresented: Binding(
            get: { proposed != nil }, set: { if !$0 { proposed = nil } }
        )) {
            if let next = proposed {
                XauXatNotificationPrivacyNotice(mode: next, onCancel: { proposed = nil }) {
                    guard available, proposed == next else { return }
                    proposed = nil
                    choose(next)
                }
                .id(next)
            }
        }
    }

    private func offRow(_ palette: XauXatPalette, last: Bool) -> some View {
        Button { choose(.off) } label: {
            NotificationRow(palette: palette, title: "Desligadas",
                            subtitle: "Abre o XauXat para receber mensagens",
                            selected: mode == .off, showSeparator: !last)
        }
        .accessibilityIdentifier(onboarding ? "onboarding.off" : "notifications.off")
        .accessibilityAddTraits(mode == .off ? .isSelected : [])
    }
}

// XauXat 0.0.1 · 8d263036 · apps/ios/Shared/Views/XauXatHomeView.swift (AGPL-3.0).
private struct XauXatNotificationPrivacyNotice: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme

    let mode: XauPushMode
    let onCancel: () -> Void
    let onEnable: () -> Void

    private var palette: XauXatPalette { XauXatPalette(colorScheme) }

    private func notificationPrivacyPoints(_ mode: XauPushMode) -> [String] {
        [
            mode == .instant
                ? "O servidor de notificações recebe o identificador Apple deste dispositivo e associa-o às filas das conversas com som."
                : "O servidor de notificações recebe o identificador Apple deste dispositivo para enviar avisos periódicos.",
            "A entrega do aviso pela Apple ocorre fora do Tor. A Apple pode observar os horários dos avisos.",
            "As mensagens continuam cifradas e seguem pelo Tor."
        ]
    }

    var body: some View {
        NavigationView {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text("Antes de ativares as notificações")
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(palette.ink)
                        .fixedSize(horizontal: false, vertical: true)

                    Text(mode == .instant ? String(localized: "Os avisos mais rápidos acrescentam metadados e recorrem à infraestrutura da Apple para a entrega.") : String(localized: "As verificações periódicas partilham menos dados de atividade, mas continuam a depender da infraestrutura da Apple."))
                        .font(.system(size: 17))
                        .foregroundStyle(palette.muted)
                        .fixedSize(horizontal: false, vertical: true)

                    VStack(alignment: .leading, spacing: 20) {
                        ForEach(Array(notificationPrivacyPoints(mode).enumerated()), id: \.offset) { index, point in
                            HStack(alignment: .top, spacing: 14) {
                                Text("\(index + 1)")
                                    .font(.custom("Courier", size: 13).weight(.bold))
                                    .foregroundStyle(palette.muted)
                                    .frame(width: 20, alignment: .leading)

                                Text(point)
                                    .font(.system(size: 15))
                                    .foregroundStyle(palette.ink)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }

                    Text("Podes voltar a desligar as notificações a qualquer momento nas Definições.")
                        .font(.custom("Courier", size: 11))
                        .foregroundStyle(palette.muted)
                        .fixedSize(horizontal: false, vertical: true)

                    Button {
                        onEnable()
                        dismiss()
                    } label: {
                        Text(mode == .instant
                            ? String(localized: "Compreendo e quero ativar as notificações imediatas")
                            : String(localized: "Compreendo e quero ativar as notificações periódicas"))
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(palette.ivoryInk)
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .background(palette.ivory)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 4)
                }
                .padding(22)
            }
            .background(palette.background.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Agora não") {
                        onCancel()
                        dismiss()
                    }
                    .foregroundStyle(palette.ink)
                }
            }
        }
    }
}

private struct NotificationRow: View {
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

private struct AgreementDocument: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct AgreementPage: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }
    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
