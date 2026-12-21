import SwiftUI
import UIKit

@MainActor
struct LocalThreadSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    @State private var identity: DirectIdentity?
    @State private var failed = false

    var body: some View {
        NavigationView {
            Group {
                if let identity = identity {
                    DirectConversationView(identity: identity)
                } else if failed {
                    Text("Não foi possível abrir a conversa neste iPhone.").padding()
                } else {
                    ProgressView()
                }
            }
            .navigationTitle("Conversa local")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fechar") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .tint(XauXatPalette(scheme).ink)
        .onChange(of: phase) { phase in
            if phase != .active && identity == nil { failed = true }
        }
        .task {
            do {
                guard UIApplication.shared.applicationState == .active,
                      UIApplication.shared.isProtectedDataAvailable else { throw XauHistory.Failure.locked }
                let resolved = try await LocalThreadSlot.shared.resolve()
                guard !Task.isCancelled, !failed else { return }
                identity = resolved
            } catch {
                failed = true
            }
        }
    }
}

// Replacing a conversation (including a profile change) must replace the
// StateObject too. No shared editor, draft, row ID or selection across peers.
@MainActor
struct DirectConversationView: View {
    let identity: DirectIdentity

    var body: some View {
        DirectThreadContent(identity: identity).id(identity)
    }
}

@MainActor
private struct DirectThreadContent: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.scenePhase) private var phase
    @StateObject private var conversation: DirectConversation

    init(identity: DirectIdentity) {
        _conversation = StateObject(wrappedValue: DirectConversation(identity: identity))
    }

    var body: some View {
        VStack(spacing: 0) {
            if phase == .active {
                switch conversation.stage {
                case .initial, .opening:
                    ProgressView("A abrir conversa…")
                case .locked:
                    retry("Conversa trancada")
                case .unavailable:
                    retry("Não foi possível abrir o histórico.")
                case .checkHistory:
                    retry("Confirma se a mensagem ficou guardada antes de voltar a escrever.")
                case .ready, .saving:
                    Label("As mensagens ficam neste iPhone. Não serão enviadas.", systemImage: "internaldrive")
                        .font(.footnote)
                        .padding(10)
                        .frame(maxWidth: .infinity)
                        .background(.regularMaterial)
                    history
                    if let warning = conversation.warning {
                        Text(verbatim: warning).font(.footnote).padding(10).background(.regularMaterial)
                    }
                    composer
                }
            } else {
                Image(systemName: "lock.fill").accessibilityLabel("Conversa trancada")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ConversationWallpaper(scheme: scheme))
        .privacySensitive()
        .task(id: phase) {
            if conversation.stage == .initial && phase == .active { await conversation.open() }
        }
        .onChange(of: phase) { phase in
            if phase != .active { conversation.lock() }
        }
        .onDisappear { conversation.lock() }
    }

    private func retry(_ message: String) -> some View {
        VStack(spacing: 16) {
            Text(verbatim: message).multilineTextAlignment(.center)
            Button("Reabrir histórico") { conversation.requestReopen() }
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding()
    }

    private var history: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(conversation.rows, id: \.rowID) { row in
                        VStack(alignment: .leading, spacing: 5) {
                            Text(verbatim: row.text)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(verbatim: row.status).font(.caption2).foregroundStyle(.secondary)
                        }
                        .modifier(ChatBubbleStyle(outgoing: row.rowID.outgoing))
                        .accessibilityIdentifier("direct.bubble")
                    }
                }
                .padding(12)
            }
            .onAppear {
                if let last = conversation.rows.last { proxy.scrollTo(last.rowID, anchor: .bottom) }
            }
            .onChange(of: conversation.rows.last?.rowID) { last in
                if let last = last { proxy.scrollTo(last, anchor: .bottom) }
            }
        }
    }

    private var composer: some View {
        let outline = RoundedRectangle(cornerRadius: 21)
        return HStack(spacing: 4) {
            TextField("Mensagem", text: Binding(get: { conversation.draft }, set: { conversation.edit($0) }))
                .submitLabel(.send)
                .disableAutocorrection(true)
                .onSubmit { Task { await conversation.submit() } }
                .accessibilityIdentifier("direct.composer")
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(scheme == .dark ? XauXatPalette(scheme).background : Color.white, in: outline)
                .overlay(outline.strokeBorder(Color.secondary.opacity(0.35), lineWidth: 0.5).allowsHitTesting(false))
                .disabled(conversation.stage != .ready)
            if conversation.stage == .saving {
                ProgressView().frame(width: 44, height: 44)
            } else {
                Button {
                    Task { await conversation.submit() }
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 35))
                        .frame(width: 44, height: 44)
                }
                .disabled(!conversation.canSubmit)
                .accessibilityLabel("Guardar na fila deste iPhone")
                .accessibilityIdentifier("direct.queue")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .background(.regularMaterial)
    }
}
