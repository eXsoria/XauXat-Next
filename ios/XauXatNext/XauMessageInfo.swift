// Visual reference: XauXat 0.0.1 ChatItemInfoView. See ios/NOTICE.md.
import SwiftUI

struct MessageActionSet {
    typealias RowID = XauHistory.Message.RowID
    let reply: ((RowID) -> Void)?
    let forward: ((ConversationExport) -> Void)?
    let edit: ((RowID) -> Void)?
    let information: (RowID) -> Void
    let react: ((ConversationReactions.Change) -> Void)?
    let erase: ((ConversationErasure) -> Void)?
    let reveal: ((RowID) async -> String?)?
    let openTimed: ((RowID, ConversationTimed.ReadPermit) async -> ConversationTimed.Opened?)?
    let reactionContact: () -> XauReactionContact
    var openAttachment: ((RowID) -> Void)?
    var inlineMedia: (@MainActor (RowID, ConversationAttachment, String) -> XauInlineMedia?)?
    var openCodeText: ((RowID) -> Void)?
    var report: (() -> Void)?
    var selected: Set<RowID>?
    var select: ((RowID) -> Void)?
}

private struct MessageActionKey: EnvironmentKey {
    static let defaultValue: MessageActionSet? = nil
}

extension EnvironmentValues {
    var messageActions: MessageActionSet? {
        get { self[MessageActionKey.self] }
        set { self[MessageActionKey.self] = newValue }
    }
}

struct MessageSelection: Identifiable {
    let id = UUID()
    let conversation: UUID
    let bookmark: ConversationBookmark
    let row: XauHistory.Message.RowID
}

struct XauMessageInfo: View {
    @ObservedObject var chat: PairedConversation
    let selection: MessageSelection
    @State private var sharing: MessageShare?
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss

    private var message: XauHistory.Message? {
        guard scene == .active, chat.subscriptionID == selection.conversation,
              let snapshot = chat.messages(in: selection.bookmark) else { return nil }
        return snapshot.rows.first { $0.rowID == selection.row }
    }

    var body: some View {
        NavigationView {
            Group {
                if let row = message {
                    List {
                        Section("Estado da mensagem") {
                            Text(verbatim: row.status)
                            if row.forwarded {
                                Label("Reencaminhada", systemImage: "arrowshape.turn.up.forward")
                            }
                            if let date = row.createdAt {
                                HStack {
                                    Text(date, style: .date)
                                    Spacer()
                                    Text(date, style: .time)
                                }
                                .foregroundColor(.secondary)
                            }
                        }
                        if let timer = row.timed {
                            Section("Mensagem temporária") {
                                Label(TimedUnit.duration(timer.ttl), systemImage: "timer")
                                if let deadline = timer.expiresAt {
                                    Text("Desaparecerá a \(deadline.formatted(date: .abbreviated, time: .standard))")
                                } else {
                                    Text("O prazo começa quando a mensagem for lida.")
                                }
                            }
                        }
                        if row.timed == nil, !row.markedDeleted, let quote = row.quote {
                            let export = ConversationExport(row, part: .quote)
                            Section("Mensagem citada") {
                                XauQuotedText(quote: quote)
                                    .contextMenu { XauExportActions(selection: export) }
                            }
                        }
                        if row.timed == nil, !row.markedDeleted { history(row) }
                    }
                    .accessibilityIdentifier("message.info")
                    .privacySensitive()
                } else {
                    Color(uiColor: .systemBackground).ignoresSafeArea()
                }
            }
            .navigationTitle("Informação")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fechar") { dismiss() }
                }
            }
        }
        .navigationViewStyle(.stack)
        .modifier(MessageExportHost(chat: chat, sharing: $sharing,
                                    enabled: message?.markedDeleted == false && message?.timed == nil))
        .onChange(of: message?.rowID) { if $0 == nil { dismiss() } }
    }

    private func history(_ row: XauHistory.Message) -> some View {
        Section("Histórico") {
            version(row.displayText, label: "Atual", export: ConversationExport(row))
            ForEach(row.previous.indices.reversed(), id: \.self) { index in
                version(row.displayText(forVersionAt: index), label: "Versão anterior",
                        export: ConversationExport(row, part: .previous(index)))
            }
            if row.edited && row.previous.isEmpty {
                Text("As versões anteriores não estão disponíveis.")
                    .font(.footnote).foregroundColor(.secondary)
            } else if row.previousTruncated {
                Text("O histórico inclui apenas algumas versões anteriores.")
                    .font(.footnote).foregroundColor(.secondary)
            }
        }
    }

    private func version(_ text: String, label: String, export: ConversationExport?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: label).font(.caption).foregroundColor(.secondary)
            XauMessageLinks(text: text, allowsLinks: false).fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, 4)
        .contextMenu { XauExportActions(selection: export) }
    }
}
