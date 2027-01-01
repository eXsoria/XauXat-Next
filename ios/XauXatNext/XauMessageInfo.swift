// UI from eXsoria/XauXat 8d263036, Chat/ChatItemInfoView.swift (spaced4ndy, SimpleX Chat 2023). AGPL-3.0, see ios/NOTICE.md.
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
    private enum CIInfoTab { case history, quote }
    @State private var tab: CIInfoTab = .history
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
                    itemInfoView(row)
                    .accessibilityIdentifier("message.info")
                    .privacySensitive()
                } else {
                    Color(uiColor: .systemBackground).ignoresSafeArea()
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Fechar")
                }
            }
        }
        .navigationViewStyle(.stack)
        .modifier(MessageExportHost(chat: chat, sharing: $sharing,
                                    enabled: message?.markedDeleted == false && message?.timed == nil))
        .onChange(of: message?.rowID) { if $0 == nil { dismiss() } }
    }

    @ViewBuilder private func itemInfoView(_ row: XauHistory.Message) -> some View {
        if row.timed == nil, !row.markedDeleted, let quote = row.quote {
            TabView(selection: $tab) {
                historyTab(row)
                    .tabItem { Label("Histórico", systemImage: "clock") }
                    .tag(CIInfoTab.history)
                page(row) {
                    Text("Em resposta a").font(.title2).padding(.bottom, 4)
                    XauQuotedText(quote: quote)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
                        .contextMenu { XauExportActions(selection: ConversationExport(row, part: .quote)) }
                }
                .tabItem { Label("Em resposta a", systemImage: "arrowshape.turn.up.left") }
                .tag(CIInfoTab.quote)
            }
        } else {
            historyTab(row)
        }
    }

    private func page<Content: View>(_ row: XauHistory.Message, @ViewBuilder content: () -> Content) -> some View {
        GeometryReader { g in
            let maxWidth = (g.size.width - 32) * 0.84
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(row.rowID.outgoing ? "Mensagem enviada" : "Mensagem recebida")
                        .font(.largeTitle).bold().padding(.bottom)
                    if let date = row.createdAt {
                        HStack {
                            Text(row.rowID.outgoing ? "Enviada em" : "Recebida em")
                            Spacer()
                            Text(verbatim: date.formatted(date: .abbreviated, time: .standard))
                                .foregroundColor(.secondary)
                        }
                    }
                    Text(verbatim: row.status).foregroundColor(.secondary)
                    if row.forwarded {
                        Label("Reencaminhada", systemImage: "arrowshape.turn.up.forward")
                    }
                    if let timer = row.timed {
                        Label(TimedUnit.duration(timer.ttl), systemImage: "timer")
                        if let deadline = timer.expiresAt {
                            Text("Desaparecerá a \(deadline.formatted(date: .abbreviated, time: .standard))")
                        } else {
                            Text("O prazo começa quando a mensagem for lida.")
                        }
                    }
                    Divider().padding(.vertical)
                    content().frame(maxWidth: max(0, maxWidth), alignment: .leading)
                }
                .padding()
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private func historyTab(_ row: XauHistory.Message) -> some View {
        page(row) {
            if row.timed == nil, !row.markedDeleted {
                Text("Histórico").font(.title2).padding(.bottom, 4)
                history(row)
            } else {
                Text("Sem histórico").foregroundColor(.secondary)
            }
        }
    }

    private func history(_ row: XauHistory.Message) -> some View {
        LazyVStack(alignment: .leading, spacing: 16) {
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
        VStack(alignment: .leading, spacing: 4) {
            XauMessageLinks(text: text, allowsLinks: false)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
            Text(verbatim: label).font(.caption).foregroundColor(.secondary)
        }
        .padding(.vertical, 4)
        .contextMenu { XauExportActions(selection: export) }
    }
}
