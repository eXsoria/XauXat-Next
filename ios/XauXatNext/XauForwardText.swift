// Visual reference: XauXat 0.0.1, ChatItemForwardingView. See ios/NOTICE.md.
import SwiftUI

struct ForwardSelection: Identifiable {
    let id = UUID()
    let bookmark: ConversationBookmark
    let message: ConversationExport
}

/// Keep only a version selection and session identities. Resolve the name,
/// photo and body from the live foreground sessions on every render.
struct XauForwardText: View {
    @ObservedObject var chat: PairedConversation
    let selection: ForwardSelection
    @EnvironmentObject private var directory: XauConversations
    @EnvironmentObject private var profile: XauProfile
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var choice: Choice?
    @State private var submitting = false

    private struct Choice {
        let contact: UUID
        let session: ConversationBookmark
    }

    private var owner: UUID? {
        guard scene == .active, profile.name != nil, let owner = profile.slotID,
              chat.bookmark === selection.bookmark,
              directory.sessions.contains(where: { $0 === chat }),
              chat.forwardCandidate(owner: owner) != nil else { return nil }
        return owner
    }

    var body: some View {
        NavigationView {
            Group {
                if let owner, let original = chat.forwardCandidate(owner: owner),
                   let text = selection.message.forward(in: original.rows)?["expected"] {
                    if let choice {
                        confirmation(choice, owner: owner, text: text)
                    } else {
                        destinations(owner: owner)
                    }
                } else {
                    Text("A mensagem já não está disponível.").foregroundColor(.secondary)
                }
            }
            .privacySensitive()
            .navigationTitle("Reencaminhar")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancelar") { dismiss() }.disabled(submitting)
                }
            }
        }
        .navigationViewStyle(.stack)
        .interactiveDismissDisabled(submitting)
        .onChange(of: owner) { if $0 == nil { query = ""; choice = nil; dismiss() } }
    }

    private func destinations(owner: UUID) -> some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = directory.sessions.filter {
            $0.forwardCandidate(owner: owner)?.matchesContactName(search, contacts: true) == true
        }
        return List {
            if candidates.isEmpty {
                Text("Nenhuma conversa encontrada.").foregroundColor(.secondary)
            }
            ForEach(candidates, id: \.subscriptionID) { destination in
                if let view = destination.forwardCandidate(owner: owner) {
                    Button {
                        choice = Choice(contact: destination.subscriptionID, session: destination.bookmark)
                    } label: {
                        contact(destination, view)
                    }
                    .disabled(!destination.canSelectMessage || directory.restoring)
                    .accessibilityIdentifier("message.forward.destination")
                }
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Pesquisar")
    }

    private func contact(_ destination: PairedConversation, _ view: PairedSnapshot) -> some View {
        HStack(spacing: 10) {
            XauXatAvatar(placement: .title, image: view.photo?.thumbnail)
            XauContactNumber(number: destination.localNumber)
            Text(verbatim: view.contactName).lineLimit(1)
            Spacer()
        }
        .foregroundColor(.primary)
        .contentShape(Rectangle())
    }

    private func confirmation(_ selected: Choice, owner: UUID, text: String) -> some View {
        let destination = directory.sessions.first { $0.subscriptionID == selected.contact }
        return List {
            if let destination, destination.bookmark === selected.session,
               let view = destination.forwardCandidate(owner: owner) {
                Section("Para") { contact(destination, view) }
                Section("Mensagem") {
                    Text(verbatim: text).fixedSize(horizontal: false, vertical: true)
                }
                Button {
                    guard !submitting, self.owner == owner else { return }
                    submitting = true
                    Task { @MainActor in
                        defer { submitting = false; dismiss() }
                        guard self.owner == owner else { return }
                        await chat.forward(selection.message, in: selection.bookmark,
                                           to: destination, session: selected.session)
                    }
                } label: {
                    if submitting { ProgressView() }
                    else { Label("Enviar", systemImage: "paperplane.fill") }
                }
                .disabled(submitting || !destination.canSelectMessage || !chat.canSelectMessage)
                .accessibilityIdentifier("message.forward.send")
            } else {
                Text("Esta conversa já não está disponível.").foregroundColor(.secondary)
            }
            Button("Escolher outra conversa") { choice = nil }.disabled(submitting)
        }
    }
}
