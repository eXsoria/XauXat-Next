import Foundation

extension GroupResponse {
    struct GroupReaction: Decodable, Equatable, Sendable {
        let emoji: String
        let mine: Bool
        let peer: Bool
        let total: Int
    }

    struct ReactionList: Equatable, Sendable {
        typealias Emoji = ConversationReactions.Emoji
        struct Badge: Identifiable, Equatable, Sendable {
            let id: Emoji
            let mine: Bool
            let count: Int
        }

        private(set) var badges: [Badge] = []
        private(set) var enabled = false
        private(set) var pending = false

        init(_ row: Row) {
            guard row.normalText != nil else { return }
            let entries = row.reactions ?? []
            guard entries.count <= Emoji.allCases.count, entries.filter(\.mine).count <= 3 else { return }
            var parsed: [Badge] = []
            for entry in entries {
                let raw = entry.emoji == Emoji.heart.glyph ? Emoji.heart.rawValue : entry.emoji
                guard let emoji = Emoji(rawValue: raw), !parsed.contains(where: { $0.id == emoji }),
                      (1...XauPlusAccess.plusGroupMembers).contains(entry.total), entry.mine || entry.peer,
                      entry.peer == (entry.total > (entry.mine ? 1 : 0)) else { return }
                parsed.append(Badge(id: emoji, mine: entry.mine, count: entry.total))
            }
            badges = parsed
            pending = row.reactionPending == true
            enabled = row.canReact == true && !pending
        }

        var choices: [Emoji] {
            guard enabled else { return [] }
            let mine = badges.filter(\.mine).map(\.id)
            return mine.count < 3 ? Emoji.allCases.filter { !mine.contains($0) } : []
        }

        func action(_ emoji: Emoji) -> String? {
            guard enabled else { return nil }
            if badges.contains(where: { $0.id == emoji && $0.mine }) { return "remove" }
            return choices.contains(emoji) ? "add" : nil
        }
    }
}

extension GroupResponse.MessageTarget {
    func reaction(_ emoji: ConversationReactions.Emoji, live: GroupResponse.Row) throws -> GroupCommand {
        guard !id.isEmpty, live.sameRevision(as: row),
              let action = GroupResponse.ReactionList(row).action(emoji),
              action == GroupResponse.ReactionList(live).action(emoji) else { throw PairedFailure.refused }
        return GroupCommand(op: "group_react", id: room, action: action, expected: row.text, row: id,
                            emoji: emoji.rawValue)
    }
}
