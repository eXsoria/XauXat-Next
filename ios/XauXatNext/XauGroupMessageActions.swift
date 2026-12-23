// Group message menu and Information follow ChatView and ChatItemInfoView (370).
import SwiftUI

struct XauGroupMessageMenu: View {
    enum Action: Equatable {
        case reply, share, copy, forward, edit, information, reveal, hide, erase, moderate, report, unavailable
        case react(ConversationReactions.Emoji)
    }
    let row: GroupResponse.Row
    let revealed: Bool
    let canEdit: Bool
    let canReply: Bool
    let mayModerate: Bool
    let mayReport: Bool
    let perform: (Action) -> Void

    var body: some View {
        let choices = GroupResponse.ReactionList(row).choices
        if !choices.isEmpty {
            XauMessageActions.reactionMenu(choices) { perform(.react($0)) }
        }
        if row.revealable {
            Button { perform(revealed ? .hide : .reveal) } label: {
                if revealed { Label("Ocultar", systemImage: "eye.slash") }
                else { Label("Revelar", systemImage: "eye") }
            }
            .accessibilityIdentifier("group.message.reveal")
        } else if row.normalText != nil {
            if canReply {
                Button { perform(.reply) } label: { Label("Responder", systemImage: "arrowshape.turn.up.left") }
                    .accessibilityIdentifier("group.message.reply")
            }
            Button { perform(.share) } label: { Label("Partilhar", systemImage: "square.and.arrow.up") }
            Button { perform(.copy) } label: { Label("Copiar", systemImage: "doc.on.doc") }
            if canEdit && row.editable {
                Button { perform(.edit) } label: { Label("Editar", systemImage: "square.and.pencil") }
                    .accessibilityIdentifier("group.message.edit")
            }
            if row.forwardable {
                Button { perform(.forward) } label: { Label("Reencaminhar", systemImage: "arrowshape.turn.up.forward") }
                    .accessibilityIdentifier("group.message.forward")
            }
        }
        Button { perform(.information) } label: { Label("Informação", systemImage: "info.circle") }
        Button(role: .destructive) { perform(.erase) } label: { Label("Apagar", systemImage: "trash") }
            .accessibilityIdentifier("group.message.erase")
        if mayModerate && row.moderatable {
            Button(role: .destructive) { perform(.moderate) } label: { Label("Moderar", systemImage: "flag") }
                .accessibilityIdentifier("group.message.moderate")
        } else if mayReport {
            Button(role: .destructive) { perform(.report) } label: { Label("Denunciar", systemImage: "flag") }
                .accessibilityIdentifier("group.message.report")
        }
        Button { perform(.unavailable) } label: { Label("Selecionar", systemImage: "checkmark.circle") }
    }
}

struct XauGroupMessageInfo: View {
    @ObservedObject var groups: XauGroups
    @ObservedObject var profile: XauProfile
    let target: GroupResponse.MessageTarget
    @Environment(\.scenePhase) private var scene
    @Environment(\.dismiss) private var dismiss
    @State private var versions: GroupResponse.MessageDetail?
    @State private var failed = false

    private var current: GroupResponse.Row? {
        guard scene == .active, profile.slotID == target.account else { return nil }
        return groups.message(target)
    }

    var body: some View {
        NavigationView {
            List {
                if let row = current {
                    Section("Estado da mensagem") {
                        if !row.outgoing { Text(verbatim: row.name ?? "Membro") }
                        if row.hidden { Text(verbatim: row.placeholder).italic() }
                        else if let status = row.status { Text(verbatim: status) }
                        if let date = row.date {
                            HStack {
                                Text(date, style: .date)
                                Spacer()
                                Text(date, style: .time)
                            }.foregroundStyle(.secondary)
                        }
                    }
                    if let text = row.normalText {
                        Section("Histórico") {
                            version(text, title: "Atual")
                            if let versions {
                                ForEach(versions.previous.indices.reversed(), id: \.self) { index in
                                    version(versions.previous[index], title: "Versão anterior")
                                }
                                if versions.truncated {
                                    Text("O histórico inclui apenas algumas versões anteriores.")
                                        .font(.footnote).foregroundStyle(.secondary)
                                } else if versions.previous.isEmpty {
                                    Text("As versões anteriores não estão disponíveis.").font(.footnote)
                                }
                            } else if failed {
                                Text("Não foi possível ler o histórico.").font(.footnote)
                            } else if row.edited {
                                ProgressView()
                            }
                        }
                    }
                }
            }
            .navigationTitle("Informação")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Fechar") { dismiss() } } }
        }
        .navigationViewStyle(.stack)
        .privacySensitive()
        .task {
            guard let current, current.edited, current.normalText != nil else { return }
            do {
                let result = try await groups.messageDetail(target, action: .versions)
                guard !Task.isCancelled, self.current != nil else { return }
                versions = result
            } catch { failed = true }
        }
        .onChange(of: current == nil) { if $0 { versions = nil; dismiss() } }
    }

    private func version(_ text: String, title: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: title).font(.caption).foregroundStyle(.secondary)
            if XauHistory.Message.protectedContent(text) { Text("Conteúdo protegido").italic() }
            else { XauMessageLinks(text: text, allowsLinks: false).fixedSize(horizontal: false, vertical: true) }
        }.padding(.vertical, 4)
    }
}
