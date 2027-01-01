// Direct chats follow ConversationAccess and XauXatHiddenChatsView in the
// 0.0.1 reference (b69f3e3b). No dependency on the old model or engine.
// Interface de eXsoria/XauXat 8d263036, XauXatHomeView.swift (AGPL-3.0-only).
import SwiftUI

extension View {
    @MainActor
    func xauArchiveCover(chat: PairedConversation, target: Binding<ConversationArchive.Entry?>) -> some View {
        fullScreenCover(item: target) { entry in
            XauProtectionSheet(action: .archive(hiding: true)) {
                XauArchivePage(hiding: (chat, entry))
            }
        }
    }
}

@MainActor
struct XauArchivePage: View {
    var hiding: (chat: PairedConversation, entry: ConversationArchive.Entry)?
    @EnvironmentObject private var profile: XauProfile
    @EnvironmentObject private var directory: XauConversations
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var scene
    @State private var pin = ""
    @State private var warning: String?
    @State private var grant: UUID?
    @State private var work: Task<Void, Never>?
    @AppStorage(XauXatPINKeypadSession.shufflePreferenceKey) private var shufflePIN = false
    @State private var keypadSession = XauXatPINKeypadSession()

    private var palette: XauXatPalette { XauXatPalette(scheme) }
    private var active: Bool {
        scene == .active && profile.name != nil &&
        UIApplication.shared.applicationState == .active && UIApplication.shared.isProtectedDataAvailable
    }
    private var canSubmit: Bool {
        active && pin.count == 6 && work == nil && !profile.busy && !profile.pinStatus.blocked
    }

    var body: some View {
        ZStack {
            if !active {
                palette.background.ignoresSafeArea()
            } else if let grant, profile.managesArchive(grant), hiding == nil {
                archived(grant)
            } else {
                challenge
            }
        }
        .background(palette.background.ignoresSafeArea())
        .navigationBarHidden(false)
        .navigationTitle("Conversas arquivadas")
        .privacySensitive()
        .onChange(of: scene) { if $0 != .active { clear() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            clear()
        }
        .onDisappear(perform: clear)
    }

    // ConversationAccessView + PasscodeView, eXsoria/XauXat 8d263036.
    // The existing Next account challenge still authorizes each operation.
    private var buttonsEnabled: Bool {
        active && work == nil && !profile.busy && !profile.pinStatus.blocked
    }

    private func cancel() {
        guard work == nil else { return }
        clear()
        dismiss()
    }

    private var cancelButton: some View {
        Button("Cancelar", action: cancel)
            .frame(minHeight: 44)
            .disabled(work != nil)
    }

    private var challenge: some View {
        GeometryReader { geometry in
            if geometry.size.width < geometry.size.height * 2 / 3 {
                ScrollView {
                    portraitLayout(geometry)
                        .frame(minHeight: geometry.size.height)
                }
            } else {
                landscapeLayout(geometry)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(palette.background.ignoresSafeArea())
        .tint(palette.ivory)
        .onChange(of: pin) { value in
            if value.count == 6 { submit() }
        }
        .onChange(of: profile.pinStatus.blocked) { blocked in
            if blocked { pin = "" }
        }
        .task {
            guard shufflePIN, pin.isEmpty, XauXatPlusEntitlements.shared.hasAccess else { return }
            keypadSession.prepareShuffle()
        }
        .task(id: profile.busy ? nil : profile.pinStatus.blocked) {
            if !profile.busy { await profile.watchPIN() }
        }
    }

    private var keypadPasscode: Binding<String> {
        Binding(get: { pin }, set: { next in
            keypadSession.beginTyping()
            pin = String(next.prefix(6))
            warning = nil
        })
    }

    private func portraitLayout(_ geometry: GeometryProxy) -> some View {
        VStack(spacing: 0) {
            heading
                .padding(.top, 32)

            passcodeIndicators
                .padding(.top, 30)

            Spacer(minLength: 28)

            PasscodeEntry(
                width: min(geometry.size.width - 40, 390),
                height: min(geometry.size.height * 0.52, 375),
                password: keypadPasscode,
                layout: .portrait,
                showsIndicators: false,
                buttonsEnabled: buttonsEnabled,
                cancel: cancel,
                digitOrder: keypadSession.digits
            )

            Spacer(minLength: 16)

            if !buttonsEnabled {
                cancelButton
            }
        }
        .padding(.horizontal, 20)
    }

    private func landscapeLayout(_ geometry: GeometryProxy) -> some View {
        HStack(spacing: 28) {
            VStack(spacing: 24) {
                heading
                passcodeIndicators
                cancelButton
            }
            .frame(maxWidth: geometry.size.width * 0.34)

            PasscodeEntry(
                width: geometry.size.width * 0.58,
                height: geometry.size.height - 28,
                password: keypadPasscode,
                layout: .landscape,
                expectedPasscodeLength: nil,
                showsIndicators: false,
                buttonsEnabled: buttonsEnabled,
                digitOrder: keypadSession.digits
            )
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 14)
    }

    private var heading: some View {
        VStack(spacing: 8) {
            Text("Introduz o PIN da aplicação")
                .foregroundStyle(palette.ink)
                .font(.system(.title2, design: .rounded).weight(.semibold))
                .multilineTextAlignment(.center)
            if let message = warning ?? profile.pinStatus.message {
                Text(verbatim: message)
                    .accessibilityIdentifier("archive.pinStatus")
                    .font(.subheadline)
                    .foregroundStyle(palette.danger)
                    .multilineTextAlignment(.center)
            } else {
                let reason = hiding == nil ? "Autentica-te para gerir as conversas arquivadas." : "Autentica-te para arquivar esta conversa."
                Text(reason)
                    .font(.subheadline)
                    .foregroundColor(palette.muted)
                    .multilineTextAlignment(.center)
            }
        }

    }

    private var passcodeIndicators: some View {
        PasscodeIndicators(passwordLength: pin.count, expectedLength: 6)
    }

    private func submit() {
        guard canSubmit else { return }
        let candidate = pin
        pin = ""
        warning = nil
        work = Task {
            defer { work = nil }
            let result = await profile.authenticateArchive(pin: candidate, hiding: hiding?.entry) {
                guard active else { return false }
                guard let hiding else { return true }
                return directory.canArchive(hiding.chat, entry: hiding.entry, profile: profile)
            }
            guard active, !Task.isCancelled else {
                if case .management(let token) = result { profile.closeArchive(token) }
                return
            }
            switch result {
            case .archived: dismiss()
            case let .management(token):
                grant = token
            case let .failure(message):
                warning = message == profile.pinStatus.message ? nil : message
            }
        }
    }

    private func clear() {
        work?.cancel()
        work = nil
        if let grant { profile.closeArchive(grant) }
        grant = nil
        pin = ""
        warning = nil
    }

    private func archived(_ token: UUID) -> some View {
        XauXatSettingsPage(spacing: 0) {
            if profile.archive.entries.isEmpty {
                Text("Não há conversas arquivadas.")
                    .font(.system(size: 14))
                    .foregroundStyle(palette.muted)
                    .frame(maxWidth: .infinity, minHeight: 160)
            } else {
                XauXatSettingsCard(palette: palette) {
                    ForEach(profile.archive.entries) { entry in
                        let contact = directory.archivedChat(entry, grant: token, profile: profile)?.snapshot
                        Button { show(entry, token) } label: {
                            HStack(spacing: 13) {
                                XauXatAvatar(placement: .more, image: contact?.photo?.thumbnail)
                                    .scaleEffect(42.0 / 48.0)
                                    .frame(width: 42, height: 42)
                                if let contact {
                                    Text(verbatim: contact.contactName)
                                        .font(.system(size: 14, weight: .bold)).lineLimit(1)
                                } else {
                                    Text("Conversa indisponível").font(.system(size: 14))
                                }
                                Spacer(minLength: 12)
                                Text("Mostrar").font(.system(size: 12, weight: .bold))
                                    .foregroundStyle(palette.muted)
                            }
                            .foregroundStyle(palette.ink)
                            .padding(.horizontal, 16)
                            .frame(minHeight: 64)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(work != nil || directory.restoring)
                        .accessibilityIdentifier("archive.show")
                    }
                }
                Text("Mostrar uma conversa devolve-a à lista sem apagar mensagens nem alterar o contacto.")
                    .font(.system(size: 11, weight: .regular, design: .default))
                    .foregroundStyle(palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 5)
                    .padding(.top, 18)
            }
            if let warning { Text(verbatim: warning).foregroundStyle(palette.danger).padding() }
        }
    }

    private func show(_ entry: ConversationArchive.Entry, _ token: UUID) {
        guard active, grant == token, work == nil, !directory.restoring else { return }
        warning = nil
        work = Task {
            defer { work = nil }
            let saved = await profile.unarchive(entry, grant: token)
            if !saved && active && !Task.isCancelled {
                warning = "Não foi possível mostrar a conversa. Tenta novamente."
            }
        }
    }
}
