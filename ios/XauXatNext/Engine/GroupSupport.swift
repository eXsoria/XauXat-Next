// Member-scoped support in ordinary groups. The outer report scope
// already binds the unlocked account, room, local role and selection.
import Foundation

extension GroupResponse.ReportScope {
    var supportTitle: String { moderating ? "Conversas com membros" : "Apoio do grupo" }
}

extension GroupResponse {
    private static func supportToken(_ token: String) -> Bool {
        guard token.utf8.count == 44, let bytes = Data(base64Encoded: token) else { return false }
        return bytes.count == 32 && bytes.base64EncodedString() == token
    }

    struct SupportTopics: Decodable, Sendable {
        let topics: [SupportTopic]

        func validated(for scope: ReportScope, members: [Member]) throws -> [SupportTopic] {
            guard topics.count <= members.count, Set(topics.map(\.member)).count == topics.count,
                  scope.moderating || (topics.count == 1 && topics[0].isMe),
                  topics.allSatisfy({ $0.matches(scope, members: members) }) else { throw PairedFailure.refused }
            return topics
        }
    }

    struct SupportTopic: Decodable, Identifiable, Equatable, Sendable {
        let member: String
        let name: String?
        let isMe: Bool
        let unreadCount: Int
        let lastMs: UInt64?
        let through: String?
        var id: String { member }
        var title: String { isMe ? "Apoio do grupo" : name ?? "Membro" }
        var date: Date? { lastMs.flatMap(SupportMessage.date) }

        func matches(_ scope: ReportScope, members: [Member]) -> Bool {
            guard supportToken(member), isMe == (member == scope.member),
                  isMe || scope.moderating, (0...256).contains(unreadCount),
                  let current = members.first(where: { $0.id == member }), current.isMe == isMe,
                  current.name == name else { return false }
            if let through { return supportToken(through) }
            return isMe && unreadCount == 0 && lastMs == nil
        }

        func action(in scope: ReportScope, delete: Bool) throws -> GroupCommand {
            guard isMe == (member == scope.member), isMe || scope.moderating,
                  !delete || (scope.moderating && !isMe), let through, supportToken(through)
            else { throw PairedFailure.refused }
            return GroupCommand(op: delete ? "group_support_delete" : "group_support_read",
                                id: scope.room, through: through, member: member)
        }
    }

    struct SupportMessage: Decodable, Equatable, Identifiable, Sendable {
        let id: String
        let name: String?
        let outgoing: Bool
        let text: String
        let timeMs: UInt64?
        let state: String?

        static func date(_ time: UInt64) -> Date? {
            guard time <= 253_402_300_799_999 else { return nil }
            return Date(timeIntervalSince1970: Double(time) / 1000)
        }

        static func accepts(_ value: String) -> Bool {
            value.utf8.count <= 4096 && !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                !value.contains("xauxat-code-lock:v1:") && !value.contains("xauxat-code-lock-file:v1:") &&
                !value.unicodeScalars.contains {
                    $0.properties.generalCategory == .control && ![9, 10, 13].contains($0.value)
                }
        }

        var valid: Bool {
            supportToken(id) && Self.accepts(text) && (outgoing ? status != nil : state == nil)
        }

        var date: Date? { timeMs.flatMap(Self.date) }

        /// The same rule as a group message: see `GroupResponse.Row`.
        var bubbleSent: Bool { GroupResponse.Row.bubbleSent(outgoing: outgoing, state: state) }

        var status: String? {
            switch state {
            case "queued", "sending": return "A enviar…"
            case "accepted": return "Enviada"
            case "cancelled": return "Envio cancelado"
            case "uncertain": return "Envio por confirmar"
            default: return nil
            }
        }
    }

    struct SupportChat: Decodable, Equatable, Sendable {
        let messages: [SupportMessage]
        let recipients: [String]
        let expected: String?

        func validated() throws -> Self {
            guard messages.count <= 256, Set(messages.map(\.id)).count == messages.count,
                  messages.allSatisfy(\.valid), Set(recipients).count == recipients.count,
                  (expected == nil) == recipients.isEmpty, recipients.allSatisfy(supportToken),
                  expected.map(supportToken) ?? true else { throw PairedFailure.invalid }
            return self
        }

        func audience(_ scope: ReportScope, topic: SupportTopic, members: [Member]) -> SupportAudience? {
            guard let expected, supportToken(expected), topic.matches(scope, members: members),
                  topic.isMe != scope.moderating, !recipients.isEmpty,
                  let target = members.first(where: { $0.id == topic.member }),
                  target.phase == (target.isMe ? "local" : "connected"), target.removing != true,
                  ["member", "observer", "author"].contains(target.role),
                  let me = members.first(where: \.isMe), me.id == scope.member,
                  me.role == scope.role.rawValue, me.phase == "local", me.removing != true else { return nil }
            let selected = members.filter {
                !$0.isMe && $0.phase == "connected" && $0.removing != true &&
                ($0.id == topic.member || ["moderator", "admin", "owner"].contains($0.role))
            }
            guard selected.count == recipients.count, Set(selected.map(\.id)) == Set(recipients) else { return nil }
            return SupportAudience(scope: scope, member: topic.member, people: selected, token: expected)
        }
    }

    // Rebuild this value from the live roster before the person confirms.
    // The Rust writer checks it again under the single group writer lock.
    struct SupportAudience: Equatable, Sendable {
        let scope: ReportScope
        let member: String
        let people: [Member]
        let token: String

        var names: String { people.map { "\($0.displayName) (\($0.roleName))" }.joined(separator: ", ") }

        func command(_ text: String, current: SupportAudience?) throws -> GroupCommand {
            guard self == current, SupportMessage.accepts(text) else { throw PairedFailure.refused }
            return GroupCommand(op: "group_support_post", id: scope.room, text: text,
                                expected: token, member: member)
        }
    }
}
