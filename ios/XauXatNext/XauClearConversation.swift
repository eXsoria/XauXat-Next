// UI from eXsoria/XauXat 8d263036, Chat/ChatInfoView.swift (SimpleX Chat). AGPL-3.0, see ios/NOTICE.md.
// UI from eXsoria/XauXat 8d263036, LocalAuth/PasscodeView.swift (Evgeny, SimpleX Chat 2023) and XauXatHomeView.swift. AGPL-3.0, see ios/NOTICE.md.
// Confirmation and owner PIN follow XauXatHomeView in 0.0.1 (370).
import SwiftUI

/// A swipe collapses immediately. Keep its confirmation on the stable
/// parent row so a later sheet cannot select a different history.
struct DeleteChatPrompt: Identifiable {
    let id = UUID()
    let request: ConversationClear?
    let explanation: String
    let removingContact: Bool

    @MainActor
    init(_ chat: PairedConversation, contact: Bool = false, details: ConversationBookmark? = nil) {
        removingContact = contact || chat.snapshot?.phase == .blocked
        let protectedList = chat.isConversationLocked && details == nil
        request = protectedList ? nil : chat.clearRequest(in: details ?? chat.bookmark,
                                                          purpose: removingContact ? .contact : .chat)
        if protectedList {
            explanation = "Destranca a conversa antes de a apagar."
        } else if removingContact {
            explanation = "Não é possível apagar o contacto neste momento. Verifica a conversa."
        } else {
            explanation = "Não é possível apagar a conversa enquanto houver alterações por confirmar."
        }
    }
}

struct DeleteChatCover: ViewModifier {
    @ObservedObject var chat: PairedConversation
    @Binding var prompt: DeleteChatPrompt?
    @Environment(\.scenePhase) private var scene
    @State private var challenge: ConversationClear?

    func body(content: Content) -> some View {
        content
            .alert(item: $prompt) { item in
                guard let request = item.request else {
                    return Alert(title: Text(item.removingContact ? "Apagar contacto" : "Apagar conversa"),
                                 message: Text(verbatim: item.explanation),
                                 dismissButton: .default(Text("OK")))
                }
                return Alert(
                    title: Text(item.removingContact ? "Apagar contacto?" : "Apagar conversa?"),
                    message: Text(item.removingContact
                        ? "O contacto, a conversa e o rascunho serão apagados definitivamente deste dispositivo. A outra pessoa não será avisada."
                        : "A conversa e as mensagens por enviar serão apagadas apenas neste dispositivo. O contacto continuará em Contactos. Esta ação é irreversível."),
                    primaryButton: .destructive(Text(item.removingContact ? "Apagar contacto" : "Apagar conversa")) {
                        if scene == .active { challenge = request }
                    },
                    secondaryButton: .cancel(Text("Cancelar"))
                )
            }
            .sheet(item: $challenge) { request in
                XauClearConversation(chat: chat, request: request)
            }
            .onChange(of: scene) { if $0 != .active { cancel() } }
            .onChange(of: chat.stage) { if $0 != .ready { cancel() } }
            .onChange(of: ObjectIdentifier(chat.bookmark)) { _ in cancel() }
    }

    private func cancel() {
        prompt = nil
        challenge = nil
    }
}

struct ClearConversationButton<Label: View>: View {
    @ObservedObject var chat: PairedConversation
    let bookmark: ConversationBookmark
    @ViewBuilder let label: () -> Label
    @Environment(\.scenePhase) private var scene
    @State private var confirm = false
    @State private var selection: ConversationClear?
    @State private var challenge: ConversationClear?
    @State private var explanation = ""

    var body: some View {
        Button(role: .destructive) {
            guard scene == .active, let snapshot = chat.messages(in: bookmark) else { return }
            selection = chat.clearRequest(in: bookmark)
            explanation = snapshot.isHistoryEmpty ? "A conversa já está vazia." : ConversationClear.unavailable
            confirm = true
        } label: { label() }
        .alert(selection == nil ? "Limpar conversa" : "Limpar conversa?", isPresented: $confirm) {
            if let selection {
                Button("Limpar", role: .destructive) {
                    if scene == .active, chat.messages(in: bookmark) != nil { challenge = selection }
                    self.selection = nil
                }
                Button("Cancelar", role: .cancel) { self.selection = nil }
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: {
            if selection != nil, scene == .active, let current = chat.messages(in: bookmark) {
                Text(verbatim: current.contactName + "\n\n") +
                    Text("Todas as mensagens, incluindo as que ainda não foram enviadas, e os avisos de mudança de nome serão apagados apenas neste dispositivo. Esta ação é irreversível.")
            } else {
                Text(verbatim: explanation)
            }
        }
        .sheet(item: $challenge) { request in
            XauClearConversation(chat: chat, request: request)
        }
        .onChange(of: scene) { if $0 != .active { cancel() } }
        .onChange(of: chat.stage) { if $0 != .ready { cancel() } }
        .onChange(of: ObjectIdentifier(chat.bookmark)) { _ in cancel() }
    }

    private func cancel() {
        confirm = false
        selection = nil
        challenge = nil
    }
}

@MainActor
private struct XauClearConversation: View {
    @ObservedObject var chat: PairedConversation
    let request: ConversationClear

    var body: some View {
        XauDeletionPIN(owner: request.scope.owner, ready: chat.stage == .ready,
                       action: request.purpose == .history ? "Limpar" : "Apagar") { candidate in
            try await chat.clearHistory(request, pin: candidate)
        }
    }
}

@MainActor
struct XauDeletionPIN: View {
    let owner: UUID
    let ready: Bool
    let action: String
    let submitPIN: @MainActor (String) async throws -> String?
    @EnvironmentObject private var profile: XauProfile
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scene
    @Environment(\.colorScheme) private var scheme
    @State private var pin = ""
    @State private var work: Task<Void, Never>?
    @State private var failure: String?

    private var palette: XauXatPalette { XauXatPalette(scheme) }
    private var active: Bool {
        scene == .active && ready && owner == profile.slotID &&
        UIApplication.shared.isProtectedDataAvailable && UIApplication.shared.applicationState == .active
    }
    private var canEnter: Bool {
        active && work == nil && !profile.busy && !profile.pinStatus.blocked && failure == nil
    }

    var body: some View {
        ZStack {
            palette.background.ignoresSafeArea()
            if active {
                if let failure {
                    VStack(spacing: 20) {
                        Text(verbatim: failure).foregroundStyle(palette.danger)
                        XauXatPrimaryButton(label: "Fechar", enabled: true) { dismiss() }
                    }
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 22)
                } else {
                    VStack(spacing: 0) {
                        PasscodeView(passcode: $pin,
                                     reason: profile.pinStatus.message ?? "Confirma com o PIN da aplicação.",
                                     buttonsEnabled: canEnter,
                                     title: "Introduz o PIN para \(action.lowercased())",
                                     onCancel: { cancel(); dismiss() })
                            .accessibilityIdentifier("thread.clear.pin")

                        // Deletion requires explicit confirmation, even with all six digits.
                        XauXatPrimaryButton(label: LocalizedStringKey(action),
                                           enabled: canEnter && pin.count == 6, action: submit)
                            .accessibilityIdentifier("thread.clear.submit")
                            .padding(.horizontal, 22)
                            .padding(.bottom, 8)
                    }
                }
            }
        }
        .privacySensitive()
        .interactiveDismissDisabled(work != nil)
        .task(id: profile.busy) { if !profile.busy { await profile.watchPIN() } }
        .onChange(of: active) { if !$0 { cancel(); dismiss() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            cancel()
            dismiss()
        }
        .onDisappear(perform: cancel)
    }

    private func submit() {
        guard canEnter, pin.count == 6 else { return }
        let candidate = pin
        pin = ""
        work = Task {
            defer { work = nil }
            do {
                failure = try await submitPIN(candidate)
                if failure == nil { dismiss() }
            } catch ConversationLock.Issue.denied {
                // The profile publishes the shared PIN counter and cooldown.
            } catch {
                failure = "Não foi possível verificar o PIN. Volta a tentar."
            }
        }
    }

    private func cancel() {
        pin = ""
        work?.cancel()
        work = nil
    }
}
