// Selection toolbar and limits from SelectableChatItemToolbars in XauXat 370.
// See ios/NOTICE.md. Each operation still uses the per-message checks.
import SwiftUI

struct XauSelectionTools: View {
    @ObservedObject var chat: PairedConversation
    let route: UUID
    let selection: ConversationSelection
    @Binding var removing: Bool
    let forward: (ForwardSelection) -> Void
    let finish: () -> Void
    @Environment(\.scenePhase) private var scene
    @State private var prompt: Prompt?
    @State private var submission: Task<Void, Never>?
    @State private var progress = 0
    @State private var problem: String?

    private struct Prompt {
        let version: UUID
        let items: [ConversationErasure]
        let allowEveryone: Bool
        let fullDelete: Bool
    }

    private var current: PairedSnapshot? {
        guard scene == .active, selection.session === chat.bookmark else { return nil }
        return chat.messages(for: route)
    }

    var body: some View {
        let snapshot = current
        let rows = snapshot?.rows ?? []
        let erase = selection.removals(in: rows, for: chat.bookmark)
        let send = selection.forwards(in: rows, for: chat.bookmark)
        VStack(spacing: 4) {
            Divider()
            if let problem {
                Text(verbatim: problem).font(.footnote).foregroundStyle(.secondary)
            } else if !removing && selection.count > 0 && erase == nil {
                Text("A seleção mudou. Volta a selecionar as mensagens.").font(.footnote)
            } else if selection.count > ConversationSelection.forwardLimit {
                Text("Podes reencaminhar até 20 mensagens e apagar até 200.").font(.footnote)
            }
            HStack(spacing: 16) {
                Button(role: .destructive) {
                    guard let erase, let snapshot else { return }
                    prompt = Prompt(version: selection.version, items: erase,
                                    allowEveryone: snapshot.phase == .active && erase.allSatisfy { $0.canMarkForEveryone() },
                                    fullDelete: snapshot.preferences?.fullDelete?.forUser == true)
                } label: { Image(systemName: "trash").frame(width: 44, height: 44) }
                .disabled(!chat.canEraseMessage || erase == nil || removing || problem != nil)
                .accessibilityLabel("Apagar seleção")
                .accessibilityIdentifier("selection.erase")
                Spacer()
                if removing { ProgressView("\(progress) de \(selection.count)") }
                Spacer()
                Button {
                    guard let list = selection.forwards(in: current?.rows ?? [], for: chat.bookmark),
                          let first = list.first else { return }
                    forward(ForwardSelection(bookmark: selection.session, message: first, following: Array(list.dropFirst())))
                } label: { Image(systemName: "arrowshape.turn.up.forward").frame(width: 44, height: 44) }
                .disabled(!chat.canSelectMessage || chat.isConversationLocked || snapshot?.confirmationPending != false ||
                          send == nil || removing || problem != nil)
                .accessibilityLabel("Reencaminhar seleção")
                .accessibilityIdentifier("selection.forward")
            }
            .padding(.horizontal, 12).frame(height: 55)
        }
        .background(.thinMaterial)
        .onDisappear { submission?.cancel(); submission = nil; prompt = nil }
        .onChange(of: selection.version) { _ in prompt = nil; problem = nil }
        .confirmationDialog("Apagar \(selection.count) mensagens?", isPresented: Binding(
            get: { prompt != nil }, set: { if !$0 { prompt = nil } }
        ), titleVisibility: .visible, presenting: prompt) { request in
            Button("Eliminar para mim", role: .destructive) { remove(request, everyone: false) }
            if request.allowEveryone {
                Button(request.fullDelete ? "Eliminar para todos" : "Marcar como eliminadas para todos", role: .destructive) {
                    remove(request, everyone: true)
                }
            }
            Button("Cancelar", role: .cancel) {}
        }
    }

    private func remove(_ request: Prompt, everyone: Bool) {
        guard !removing, request.version == selection.version, let view = current, chat.canEraseMessage,
              !everyone || (request.allowEveryone && view.phase == .active &&
                            request.fullDelete == (view.preferences?.fullDelete?.forUser == true)),
              selection.removals(in: view.rows, for: chat.bookmark) != nil else { return }
        removing = true
        progress = 0
        submission = Task { @MainActor in
            defer { if !Task.isCancelled { submission = nil; removing = false } }
            for entry in request.items {
                guard !Task.isCancelled, let rows = current?.rows, chat.canEraseMessage,
                      entry.command(in: rows) != nil else { break }
                if everyone {
                    await chat.retract(entry, fullDelete: request.fullDelete, in: selection.session)
                } else {
                    await chat.erase(entry, in: selection.session)
                }
                let expected: ConversationErasure.Pending = everyone ? .mark(entry.target) : .local(entry.target)
                guard !Task.isCancelled, let rows = current?.rows, expected.completed(in: rows) else { break }
                progress += 1
            }
            guard !Task.isCancelled, current != nil else { return }
            if progress == request.items.count { finish() }
            else {
                problem = "Operação interrompida. Concluídas \(progress) de \(request.items.count). Confirma a conversa antes de repetir."
            }
        }
    }
}
