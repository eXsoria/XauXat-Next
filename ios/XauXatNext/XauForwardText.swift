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
    @State private var submission: Task<Void, Never>?
    @State private var needsDownload = false
    private var submitting: Bool { submission != nil }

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
                   let item = selection.message.resolveForward(in: original.rows) {
                    if let choice {
                        confirmation(choice, owner: owner, item: item)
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
        .onChange(of: owner) { if $0 == nil { submission?.cancel(); query = ""; choice = nil; dismiss() } }
        .onDisappear { submission?.cancel() }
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

    @ViewBuilder private func preview(_ item: ConversationExport.Forward) -> some View {
        if let file = item.file {
            if let bytes = ConversationAttachment.previewBytes(file.preview) {
                XauAttachmentImage(data: bytes, pixels: 480).frame(maxHeight: 180)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: file.name).lineLimit(3)
                Text(verbatim: xauFileSize(file.size)).font(.footnote).foregroundColor(.secondary)
            }
        }
        if !item.expected.isEmpty, item.file?.name != item.expected {
            Text(verbatim: item.expected).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func submit(_ selected: Choice, to destination: PairedConversation, owner: UUID) {
        guard !submitting, self.owner == owner else { return }
        let download = needsDownload
        submission = Task { @MainActor in
            defer { submission = nil }
            guard !Task.isCancelled, self.owner == owner,
                  directory.sessions.contains(where: { $0 === destination }) else { return }
            let result = await chat.forward(selection.message, in: selection.bookmark,
                                            to: destination, session: selected.session, downloadFirst: download)
            guard !Task.isCancelled, self.owner == owner else { return }
            switch result {
            case .done: dismiss()
            case .needsDownload: needsDownload = true
            }
        }
    }

    private func confirmation(_ selected: Choice, owner: UUID, item: ConversationExport.Forward) -> some View {
        let destination = directory.sessions.first { $0.subscriptionID == selected.contact }
        return List {
            if let destination, destination.bookmark === selected.session,
               let view = destination.forwardCandidate(owner: owner) {
                Section("Para") { contact(destination, view) }
                Section("Mensagem") { preview(item) }
                if needsDownload && !submitting {
                    Text("Este anexo ainda não está no dispositivo. Para o reencaminhar, é preciso descarregá-lo primeiro.")
                        .font(.footnote).foregroundColor(.secondary)
                }
                if submitting && item.file != nil {
                    if chat !== destination {
                        XauTransferStatus(transfers: chat.transfers)
                    }
                    XauTransferStatus(transfers: destination.transfers)
                }
                Button { submit(selected, to: destination, owner: owner) } label: {
                    if submitting { ProgressView() }
                    else if needsDownload { Label("Descarregar e reencaminhar", systemImage: "arrow.down.circle") }
                    else { Label("Enviar", systemImage: "paperplane.fill") }
                }
                .disabled(submitting || !destination.canSelectMessage || !chat.canSelectMessage)
                .accessibilityIdentifier("message.forward.send")
            } else {
                Text("Esta conversa já não está disponível.").foregroundColor(.secondary)
            }
            Button("Escolher outra conversa") { needsDownload = false; choice = nil }.disabled(submitting)
        }
    }
}
