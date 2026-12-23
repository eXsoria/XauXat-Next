// Explicit live mode follows SendMessageView in XauXat 370. See ios/NOTICE.md.
import SwiftUI

@MainActor
struct XauLiveComposer: View {
    @ObservedObject var chat: PairedConversation
    let session: UUID
    let focus: FocusState<Bool>.Binding
    let visible: Bool
    @Environment(\.scenePhase) private var scene
    @State private var cancelling = false
    @State private var submitting = false

    private var current: ConversationLive? {
        guard scene == .active, let writing = chat.liveWriting, writing.session == session,
              writing.bookmark === chat.bookmark, chat.messages(for: writing.route)?.phase == .active else { return nil }
        return writing
    }

    private var updating: Bool {
        visible && !cancelling && !submitting && current?.stopped == false && current?.finalising == false
    }

    var body: some View {
        if let writing = current {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Label(writing.stopped ? "Transmissão em pausa" : "Em direto", systemImage: "bolt.fill")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    if writing.finalising { ProgressView() }
                    else {
                        Button("Cancelar", role: .destructive) { cancelling = true }
                            .accessibilityIdentifier("composer.live.cancel")
                            .disabled(chat.busy)
                    }
                }
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.regularMaterial)
                XauConversationComposer(
                    draft: Binding(get: { current?.text ?? "" }, set: { chat.typeLive($0, session: session) }),
                    focus: focus,
                    canSend: visible && !chat.busy && !writing.finalising && ConversationLive.valid(writing.text),
                    submit: { perform(.finish) }, unavailable: {}, writingLive: true
                )
                .disabled(writing.finalising)
            }
            .privacySensitive()
            .onAppear { focus.wrappedValue = true }
            .task(id: updating) {
                while !Task.isCancelled && updating {
                    await chat.dispatchLive(.update, session: session)
                    do { try await Task.sleep(nanoseconds: 3_000_000_000) } catch { return }
                }
            }
            .confirmationDialog("Cancelar a mensagem em direto?", isPresented: $cancelling,
                                titleVisibility: .visible) {
                Button("Cancelar mensagem", role: .destructive) { perform(.cancel) }
                Button("Continuar a escrever", role: .cancel) {}
            } message: {
                Text("O contacto pode já ter visto o texto enviado. A eliminação depende das regras da conversa.")
            }
        }
    }

    private func perform(_ action: ConversationLive.Action) {
        guard visible, current != nil, !chat.busy, !submitting else { return }
        submitting = true
        Task { @MainActor in
            defer { submitting = false }
            guard visible, current != nil else { return }
            await chat.dispatchLive(action, session: session)
        }
    }
}
