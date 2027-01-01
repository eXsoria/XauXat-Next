// UI from eXsoria/XauXat 8d263036, Chat/ComposeMessage/SendMessageView.swift (SimpleX Chat). AGPL-3.0, see ios/NOTICE.md.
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
    @State private var fullDelete = false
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
                    Label {
                        Text(writing.stopped ? "Transmissão em pausa" : "Em direto")
                            .font(.subheadline.weight(.medium))
                    } icon: {
                        Image(systemName: "bolt.fill")
                            .resizable().scaledToFit()
                            .frame(width: 20, height: 20)
                    }
                    Spacer()
                    if writing.finalising { ProgressView() }
                    else {
                        Button {
                            fullDelete = chat.messages(for: writing.route)?.preferences?.fullDelete?.forUser == true
                            cancelling = true
                        } label: {
                            Image(systemName: "multiply")
                                .resizable().scaledToFit()
                                .frame(width: 15, height: 15)
                                .frame(width: 29, height: 29)
                                .padding([.bottom, .horizontal], 4)
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityIdentifier("composer.live.cancel")
                        .accessibilityLabel("Cancelar mensagem em direto")
                        .disabled(chat.busy)
                    }
                }
                .padding(.horizontal, 14).frame(minHeight: 44)
                .background(.regularMaterial)
                XauConversationComposer(
                    draft: Binding(get: { current?.text ?? "" }, set: { chat.typeLive($0, session: session) }),
                    focus: focus,
                    canSend: visible && !chat.busy && !writing.finalising && ConversationLive.valid(writing.text),
                    submit: { perform(.finish) }, unavailable: {}, writingLive: true,
                    pulseLiveButton: updating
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
                Button(fullDelete ? "Cancelar e eliminar para todos" : "Cancelar mensagem", role: .destructive) {
                    perform(.cancel, deleting: fullDelete)
                }
                Button("Continuar a escrever", role: .cancel) {}
            } message: {
                Text(fullDelete ? "O texto será apagado aqui e será pedida a eliminação ao contacto. A outra pessoa pode já ter guardado uma cópia."
                                : "A mensagem enviada será marcada como eliminada. A outra pessoa pode já ter visto o texto.")
            }
        }
    }

    private func perform(_ action: ConversationLive.Action, deleting: Bool = false) {
        guard visible, current != nil, !chat.busy, !submitting else { return }
        submitting = true
        Task { @MainActor in
            defer { submitting = false }
            guard visible, current != nil else { return }
            await chat.dispatchLive(action, session: session, fullDelete: deleting)
        }
    }
}

// Keep the visual timer separate from dispatchLive and its network cadence.
struct XauLiveSendPulse: ViewModifier {
    let enabled: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var small = false

    func body(content: Content) -> some View {
        let animate = enabled && !reduceMotion
        let size: CGFloat = animate && small ? 26 : 29
        return content
            .frame(width: size, height: size)
            .opacity(animate && small ? 0.75 : 1)
            .task(id: animate) {
                small = false
                guard animate else { return }
                while !Task.isCancelled {
                    do { try await Task.sleep(nanoseconds: 750_000_000) } catch { return }
                    guard !Task.isCancelled else { return }
                    withAnimation(.easeInOut(duration: 0.7)) { small.toggle() }
                }
            }
    }
}
