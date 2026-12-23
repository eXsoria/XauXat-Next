// Direct chats follow ConversationAccess and XauXatHiddenChatsView in the
// 0.0.1 reference (b69f3e3b). No dependency on the old model or engine.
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
    @FocusState private var focused: Bool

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

    private var challenge: some View {
        ScrollView {
            VStack(spacing: 20) {
                if hiding != nil {
                    HStack {
                        Spacer()
                        Button { dismiss() } label: {
                            Image(systemName: "xmark").font(.title2).frame(width: 44, height: 44)
                        }
                        .disabled(work != nil)
                        .accessibilityLabel("Cancelar")
                    }
                }
                Image(systemName: "archivebox").font(.largeTitle).padding(.top, 30)
                Text("Introduz o PIN da aplicação")
                    .font(.title2.bold())
                Text(hiding == nil ? "Autentica-te para gerir as conversas arquivadas."
                     : "Autentica-te para arquivar esta conversa.")
                    .foregroundStyle(palette.muted)
                ZStack {
                    HStack(spacing: 16) {
                        ForEach(0..<6, id: \.self) { i in
                            Circle()
                                .fill(i < pin.count ? palette.ivory : Color.clear)
                                .overlay(Circle().stroke(palette.ivory, lineWidth: 1))
                                .frame(width: 21, height: 21)
                        }
                    }
                    .accessibilityHidden(true)
                    SecureField("", text: Binding(get: { pin }, set: { value in
                        pin = String(value.filter { $0.isASCII && $0.isNumber }.prefix(6))
                        warning = nil
                    }))
                    .keyboardType(.numberPad)
                    .focused($focused)
                    .foregroundColor(.clear).tint(.clear)
                    .frame(height: 44)
                    .disabled(work != nil || profile.pinStatus.blocked)
                    .accessibilityLabel("PIN de seis dígitos")
                    .accessibilityIdentifier("archive.pin")
                }
                .contentShape(Rectangle())
                .onTapGesture { if !profile.pinStatus.blocked { focused = true } }
                if let message = warning ?? profile.pinStatus.message {
                    Text(verbatim: message)
                        .monospacedDigit()
                        .foregroundStyle(palette.danger)
                        .accessibilityIdentifier("archive.pinStatus")
                }
                XauXatPrimaryButton(label: hiding == nil ? "Continuar" : "Arquivar",
                                    enabled: canSubmit, action: submit)
                    .accessibilityIdentifier("archive.submit")
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .multilineTextAlignment(.center)
            .foregroundStyle(palette.ink)
        }
        .onAppear { focused = !profile.pinStatus.blocked }
        .onChange(of: profile.pinStatus.blocked) { blocked in
            if blocked { pin = "" }
            focused = !blocked && active
        }
        .task(id: profile.busy ? nil : profile.pinStatus.blocked) {
            if !profile.busy { await profile.watchPIN() }
        }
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
                focused = false
                grant = token
            case let .failure(message):
                warning = message == profile.pinStatus.message ? nil : message
                focused = !profile.pinStatus.blocked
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
                XauXatSettingsFooter {
                    Text("Mostrar uma conversa devolve-a à lista sem apagar mensagens nem alterar o contacto.")
                }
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
