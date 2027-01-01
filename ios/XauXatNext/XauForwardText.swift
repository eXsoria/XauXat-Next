// UI from eXsoria/XauXat 8d263036, Chat/ChatItemForwardingView.swift (spaced4ndy, SimpleX Chat 2024). AGPL-3.0, see ios/NOTICE.md.
// Visual reference: XauXat 0.0.1, ChatItemForwardingView. See ios/NOTICE.md.
import SwiftUI

struct ForwardSelection: Identifiable {
    let id = UUID()
    let bookmark: ConversationBookmark
    let message: ConversationExport
    var following: [ConversationExport] = []
    var messages: [ConversationExport] { [message] + following }
}

/// Keep only a version selection and session identities. Resolve the name,
/// photo and body from the live foreground sessions on every render.
struct XauForwardText: View {
    @ObservedObject var chat: PairedConversation
    let selection: ForwardSelection
    @EnvironmentObject private var directory: XauConversations
    var body: some View {
        XauForwardPicker(groups: directory.groups, source: .contact(chat, selection))
    }
}

@MainActor
struct XauForwardPicker: View {
    enum Source {
        case contact(PairedConversation, ForwardSelection)
        case group(GroupResponse.MessageTarget)
    }

    @ObservedObject var groups: XauGroups
    let source: Source
    @EnvironmentObject private var directory: XauConversations
    @EnvironmentObject private var profile: XauProfile
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var choice: Choice?
    @State private var submission: Task<Void, Never>?
    @State private var needsDownload = false
    @State private var sent = 0
    @State private var failure: String?
    private var submitting: Bool { submission != nil }

    private enum Choice {
        case contact(PairedConversation, ConversationBookmark)
        case group(XauGroups.ForwardRoom)
    }

    private struct Preview {
        let expected: String
        let file: ConversationAttachment?
    }

    private var owner: UUID? {
        guard scene == .active, profile.name != nil, let owner = profile.slotID,
              directory.groups === groups else { return nil }
        switch source {
        case let .contact(chat, selection):
            guard chat.bookmark === selection.bookmark, directory.sessions.contains(where: { $0 === chat }),
                  chat.forwardCandidate(owner: owner) != nil else { return nil }
        case let .group(target):
            guard owner == target.account, groups.forwardSource(target) != nil else { return nil }
        }
        return owner
    }

    private func items(for owner: UUID) -> [Preview]? {
        switch source {
        case let .contact(chat, selection):
            guard let original = chat.forwardCandidate(owner: owner),
                  selection.messages.count <= ConversationSelection.forwardLimit else { return nil }
            var remaining: [Preview] = []
            for entry in selection.messages.dropFirst(sent) {
                guard let item = entry.resolveForward(in: original.rows) else { return nil }
                remaining.append(Preview(expected: item.expected, file: item.file))
            }
            return remaining
        case let .group(target):
            guard let text = groups.forwardSource(target)?.normalText else { return nil }
            return [Preview(expected: text, file: nil)]
        }
    }

    var body: some View {
        NavigationView {
            Group {
                if let owner, let items = items(for: owner) {
                    if let choice {
                        confirmation(choice, owner: owner, items: items)
                    } else {
                        destinations(owner: owner, includeGroups: items.allSatisfy { $0.file == nil })
                    }
                } else {
                    Text(sent == 0 ? "A mensagem já não está disponível." :
                        "A seleção mudou. Já foram guardadas \(sent) mensagens para envio.").foregroundColor(.secondary)
                }
            }
            .privacySensitive()
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Cancelar") { dismiss() }.disabled(submitting)
                }
                ToolbarItem(placement: .principal) {
                    Text("Reencaminhar").bold()
                }
            }
        }
        .navigationViewStyle(.stack)
        .interactiveDismissDisabled(submitting)
        .onChange(of: owner) { if $0 == nil { submission?.cancel(); query = ""; choice = nil; dismiss() } }
        .onDisappear { submission?.cancel() }
    }

    private func destinations(owner: UUID, includeGroups: Bool) -> some View {
        let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidates = directory.sessions.filter {
            $0.forwardCandidate(owner: owner)?.matchesContactName(search, contacts: true) == true
        }
        let rooms = groups.rooms.compactMap { row -> XauGroups.ForwardRoom? in
            guard includeGroups, !row.locked, search.isEmpty || row.title.localizedStandardContains(search)
            else { return nil }
            return groups.forwardRoom(row.id, owner: owner)
        }
        return VStack(alignment: .leading) {
            if search.isEmpty && candidates.isEmpty && rooms.isEmpty {
                Text("Sem conversas filtradas")
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(candidates, id: \.subscriptionID) { destination in
                        if let view = destination.forwardCandidate(owner: owner) {
                            Button {
                                choice = .contact(destination, destination.bookmark)
                            } label: {
                                contact(destination, view)
                            }
                            .disabled(!destination.canSelectMessage || directory.restoring)
                            .accessibilityIdentifier("message.forward.destination")
                        }
                    }
                    ForEach(rooms) { room in
                        Button { choice = .group(room) } label: { roomLabel(room) }
                            .disabled(groups.busy || directory.restoring)
                            .accessibilityIdentifier("message.forward.group")
                    }
                }
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
            }
        }
    }

    private func contact(_ destination: PairedConversation, _ view: PairedSnapshot) -> some View {
        HStack {
            XauXatAvatar(placement: .title, image: view.photo?.thumbnail)
                .scaleEffect(30.0 / 32.0)
                .frame(width: 30, height: 30)
                .padding(.trailing, 2)
            Text(verbatim: view.contactName).foregroundColor(.primary).lineLimit(1)
            XauContactNumber(number: destination.localNumber)
            if view.profilePrivate {
                Spacer()
                Image(systemName: "theatermasks")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 22, height: 22)
                    .foregroundColor(.secondary)
                    .accessibilityLabel("Anónimo")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func roomLabel(_ room: XauGroups.ForwardRoom) -> some View {
        HStack {
            Image(systemName: "person.2.circle.fill")
                .resizable().scaledToFit()
                .frame(width: 30, height: 30)
                .padding(.trailing, 2)
                .foregroundColor(.secondary)
            Text(verbatim: room.title).foregroundColor(.primary).lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder private func preview(_ item: Preview) -> some View {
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
            Text(verbatim: MessageFormatting.preview(item.expected)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func current(_ selected: Choice, owner: UUID) -> Bool {
        switch selected {
        case let .contact(chat, bookmark):
            return directory.sessions.contains(where: { $0 === chat }) &&
                chat.bookmark === bookmark && chat.forwardCandidate(owner: owner) != nil
        case let .group(room):
            return groups.forwardRoom(room.id, owner: owner) == room
        }
    }

    private func ready(_ selected: Choice) -> Bool {
        guard !submitting, !directory.restoring, failure == nil else { return false }
        switch source {
        case let .contact(chat, selection):
            guard sent < selection.messages.count, chat.canSelectMessage else { return false }
        case .group: guard !groups.busy else { return false }
        }
        switch selected {
        case let .contact(chat, _): return chat.canSelectMessage
        case .group: return !groups.busy
        }
    }

    private func submit(_ selected: Choice, owner: UUID) {
        guard ready(selected), self.owner == owner else { return }
        submission = Task { @MainActor in
            defer { submission = nil }
            guard !Task.isCancelled, self.owner == owner, current(selected, owner: owner) else { return }
            do {
                switch source {
                case let .contact(chat, selection):
                    let batch = selection.messages
                    while sent < batch.count {
                        guard !Task.isCancelled, self.owner == owner, current(selected, owner: owner),
                              items(for: owner) != nil else { throw PairedFailure.refused }
                        switch selected {
                        case let .contact(destination, session):
                            let result = await chat.forward(batch[sent], in: selection.bookmark, to: destination,
                                                            session: session, downloadFirst: needsDownload)
                            switch result {
                            case .needsDownload:
                                if !Task.isCancelled, self.owner == owner { needsDownload = true }
                                return
                            case .failed:
                                if !Task.isCancelled, self.owner == owner {
                                    failure = sent > 0
                                        ? "O reencaminhamento parou aqui. As mensagens anteriores já ficaram guardadas para envio. Verifica o destino antes de repetir as restantes."
                                        : (chat.notice ?? "O envio foi interrompido. Verifica a conversa de destino.")
                                }
                                return
                            case .done: break
                            }
                        case let .group(room):
                            try await groups.forward(.fromContact(chat, selection.bookmark, batch[sent], room),
                                                     profile: profile)
                        }
                        // Only the confirmed prefix may be skipped when a later
                        // attachment needs a separate download decision.
                        sent += 1
                        needsDownload = false
                    }
                case let .group(target):
                    switch selected {
                    case let .contact(chat, session):
                        try await groups.forward(.toContact(target, chat, session), profile: profile)
                    case let .group(room):
                        try await groups.forward(.between(target, room), profile: profile)
                    }
                }
                if !Task.isCancelled, self.owner == owner { dismiss() }
            } catch {
                guard !Task.isCancelled, self.owner == owner else { return }
                failure = (error as? PairedFailure) == .refused
                    ? "A mensagem ou o destino mudou. Escolhe novamente."
                    : "Não foi possível confirmar o envio. Verifica a conversa de destino antes de repetir."
            }
        }
    }

    private func confirmation(_ selected: Choice, owner: UUID, items: [Preview]) -> some View {
        List {
            if sent > 0 {
                Text("Guardadas para envio: \(sent) de \(sent + items.count)").font(.footnote)
            }
            if current(selected, owner: owner) {
                Section("Para") {
                    switch selected {
                    case let .contact(destination, _):
                        if let view = destination.forwardCandidate(owner: owner) { contact(destination, view) }
                    case let .group(room): roomLabel(room)
                    }
                }
                Section(items.count == 1 ? "Mensagem" : "Mensagens") {
                    ForEach(items.indices, id: \.self) { index in preview(items[index]) }
                }
                if needsDownload && !submitting {
                    Text("Este anexo ainda não está no dispositivo. Para o reencaminhar, é preciso descarregá-lo primeiro.")
                        .font(.footnote).foregroundColor(.secondary)
                }
                if submitting, items.first?.file != nil, case let .contact(chat, _) = source,
                   case let .contact(destination, _) = selected {
                    if chat !== destination {
                        XauTransferStatus(transfers: chat.transfers)
                    }
                    XauTransferStatus(transfers: destination.transfers)
                }
                if let failure { Text(verbatim: failure).font(.footnote).foregroundColor(.secondary) }
                Button { submit(selected, owner: owner) } label: {
                    if submitting { ProgressView() }
                    else if needsDownload { Label("Descarregar e reencaminhar", systemImage: "arrow.down.circle") }
                    else { Label("Enviar", systemImage: "paperplane.fill") }
                }
                .disabled(!ready(selected))
                .accessibilityIdentifier("message.forward.send")
            } else {
                Text("Esta conversa já não está disponível.").foregroundColor(.secondary)
            }
            if sent == 0 {
                Button("Escolher outra conversa") { needsDownload = false; failure = nil; choice = nil }
                    .disabled(submitting)
            }
        }
    }
}
