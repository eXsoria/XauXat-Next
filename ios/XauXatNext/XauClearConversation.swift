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
                    if scene == .active { challenge = selection }
                    self.selection = nil
                }
                Button("Cancelar", role: .cancel) { self.selection = nil }
            } else {
                Button("OK", role: .cancel) {}
            }
        } message: {
            if selection != nil {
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
    @FocusState private var focused: Bool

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
                ScrollView {
                    VStack(spacing: 20) {
                        HStack {
                            Spacer()
                            Button { dismiss() } label: {
                                Image(systemName: "xmark").font(.title2).frame(width: 44, height: 44)
                            }
                            .accessibilityLabel("Cancelar")
                            .disabled(work != nil)
                        }
                        Image(systemName: "lock.fill").font(.largeTitle).padding(.top, 30)
                        Text("Introduz o PIN para \(action.lowercased())").font(.title2.bold())
                        if let failure {
                            Text(verbatim: failure).foregroundStyle(palette.danger)
                            XauXatPrimaryButton(label: "Fechar", enabled: true) { dismiss() }
                        } else {
                            Text("Confirma com o PIN da aplicação.").foregroundStyle(palette.muted)
                            pinField
                            if let message = profile.pinStatus.message {
                                Text(verbatim: message).monospacedDigit().foregroundStyle(palette.danger)
                            }
                            XauXatPrimaryButton(label: LocalizedStringKey(action), enabled: canEnter && pin.count == 6, action: submit)
                                .accessibilityIdentifier("thread.clear.submit")
                        }
                    }
                    .padding(.horizontal, 22)
                    .padding(.top, 12)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(palette.ink)
                }
            }
        }
        .privacySensitive()
        .interactiveDismissDisabled(work != nil)
        .task(id: profile.busy) { if !profile.busy { await profile.watchPIN() } }
        .onChange(of: canEnter) { focused = $0 }
        .onChange(of: active) { if !$0 { cancel(); dismiss() } }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataWillBecomeUnavailableNotification)) { _ in
            cancel()
            dismiss()
        }
        .onDisappear(perform: cancel)
    }

    private var pinField: some View {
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
            SecureField("", text: Binding(get: { pin }, set: {
                pin = String($0.filter { $0.isASCII && $0.isNumber }.prefix(6))
            }))
            .keyboardType(.numberPad)
            .focused($focused)
            .foregroundColor(.clear).tint(.clear)
            .frame(height: 44)
            .disabled(!canEnter)
            .accessibilityLabel("PIN de seis dígitos")
            .accessibilityIdentifier("thread.clear.pin")
        }
        .contentShape(Rectangle())
        .onTapGesture { if canEnter { focused = true } }
        .onAppear { focused = canEnter }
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
