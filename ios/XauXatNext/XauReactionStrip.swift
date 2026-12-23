// Adapted from XauXat 0.0.1 ChatView. Copyright © 2022 SimpleX Chat.
// The Next engine supplies the two authors and owns pending changes. See ios/NOTICE.md.
import SwiftUI

struct XauReactionStrip: View {
    let selection: ConversationReactions.Selection
    private var reactions: ConversationReactions { selection.reactions }
    @Environment(\.messageActions) private var actions
    @Environment(\.sizeCategory) private var size

    var body: some View {
        VStack(alignment: selection.target.outgoing ? .trailing : .leading, spacing: 0) {
            if size.isAccessibilityCategory {
                badges
            } else {
                HStack(spacing: 4) { badges }
            }
            if reactions.pending {
                Text("A enviar reação…")
                    .font(.caption2).foregroundColor(.secondary)
                    .accessibilityIdentifier("message.reaction.pending")
            }
        }
    }

    private var badges: some View {
        ForEach(reactions.entries) { entry in
            badge(entry)
                .contextMenu {
                    if entry.peer, let actions { actions.reactionContact() }
                    if entry.mine {
                        Button {} label: { Label("Tu", systemImage: "person.crop.circle.fill") }
                            .disabled(true)
                    }
                }
                .accessibilityIdentifier("message.reaction")
        }
    }

    @ViewBuilder private func badge(_ entry: ConversationReactions.Entry) -> some View {
        let label = HStack(spacing: 4) {
            Text(verbatim: entry.emoji.glyph)
            if entry.total > 1 {
                Text(verbatim: String(entry.total))
                    .fontWeight(entry.mine ? .bold : .light)
                    .foregroundColor(entry.mine ? Color.accentColor : .secondary)
            }
        }
        .font(.caption)
        .padding(.horizontal, 6).padding(.vertical, 4)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityValue(entry.mine ? (entry.peer ? "Tu e o contacto" : "Tu") : "Contacto")

        if let react = actions?.react, let change = selection.change(entry.emoji) {
            Button { react(change) } label: { label }
                .buttonStyle(.plain)
                .accessibilityHint(change.add ? "Adicionar reação" : "Retirar reação")
        } else {
            label
        }
    }
}

/// Read the live contact only while its original unlocked session is presented.
struct XauReactionContact: View {
    @ObservedObject var chat: PairedConversation
    let bookmark: ConversationBookmark
    let open: () -> Void
    @Environment(\.scenePhase) private var scene

    var body: some View {
        if scene == .active, chat.stage == .ready, chat.bookmark === bookmark,
           let snapshot = chat.snapshot, snapshot.phase.hasHistory {
            Button(action: open) {
                Label {
                    Text(verbatim: snapshot.name)
                } icon: {
                    XauXatAvatar(placement: .title, image: snapshot.photo?.thumbnail)
                }
            }
            .privacySensitive()
        }
    }
}
