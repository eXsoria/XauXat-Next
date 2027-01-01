// UI from eXsoria/XauXat 8d263036, Chat/ChatView.swift. AGPL-3.0, see ios/NOTICE.md.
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

/// A group exposes participant counts. Only the local member's own
/// reaction is identified, so the peer menu of a direct chat is omitted.
struct XauGroupReactionStrip: View {
    let reactions: GroupResponse.ReactionList
    let outgoing: Bool
    let perform: (ConversationReactions.Emoji) -> Void
    @Environment(\.sizeCategory) private var size

    var body: some View {
        let columns = size.isAccessibilityCategory ? 1 : 4
        return VStack(alignment: outgoing ? .trailing : .leading, spacing: 2) {
            ForEach(Array(stride(from: 0, to: reactions.badges.count, by: columns)), id: \.self) { start in
                HStack(spacing: 4) {
                    ForEach(reactions.badges.dropFirst(start).prefix(columns)) { badge in
                        Button { perform(badge.id) } label: {
                            HStack(spacing: 4) {
                                Text(verbatim: badge.id.glyph)
                                if badge.count > 1 {
                                    Text(verbatim: String(badge.count))
                                        .fontWeight(badge.mine ? .bold : .light)
                                        .foregroundColor(badge.mine ? Color.accentColor : .secondary)
                                }
                            }
                            .font(.caption)
                            .padding(.horizontal, 6).padding(.vertical, 4)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(reactions.action(badge.id) == nil)
                        .accessibilityValue(badge.mine ? "Reagiste" : "Não reagiste")
                        .accessibilityHint(badge.mine ? "Retirar reação" : "Adicionar reação")
                        .accessibilityIdentifier("group.message.reaction")
                    }
                }
            }
            if reactions.pending {
                Text("A enviar reação…").font(.caption2).foregroundStyle(.secondary)
            }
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
        if scene == .active, let snapshot = chat.messages(in: bookmark) {
            Button(action: open) {
                Label {
                    Text(verbatim: snapshot.contactName)
                } icon: {
                    XauXatAvatar(placement: .title, image: snapshot.photo?.thumbnail)
                }
            }
            .privacySensitive()
        }
    }
}
