import Foundation

struct ContactPreferences: Decodable, Equatable, Sendable {
    enum Choice: String, Decodable, Sendable, Identifiable {
        case inherited = "default"
        case yes, no, always, unknown
        var id: String { rawValue }
        var label: String {
            switch self {
            case .inherited: return "Predefinição (Sim)"
            case .yes: return "Sim"
            case .no: return "Não"
            case .always: return "Sempre"
            case .unknown: return "Por confirmar"
            }
        }
    }

    struct Feature: Decodable, Equatable, Sendable {
        let choice: Choice
        let peer: Choice
        let forUser: Bool
        let forContact: Bool

        private enum CodingKeys: String, CodingKey {
            case choice, peer
            case forUser = "for_user"
            case forContact = "for_contact"
        }

        var availability: String {
            switch (forUser, forContact) {
            case (true, true): return "Disponível para ambos"
            case (true, false): return "Disponível apenas para ti"
            case (false, true): return "Disponível apenas para o contacto"
            case (false, false): return "Indisponível para ambos"
            }
        }
    }

    let editable: Bool
    let reactions: Feature
    let timedMessages: Feature
    let fullDelete: Feature?
    let voice: Feature?
    let calls: Feature?

    private enum CodingKeys: String, CodingKey {
        case editable, reactions, voice, calls
        case timedMessages = "timed_messages"
        case fullDelete = "full_delete"
    }

    struct Edit: Equatable {
        static let toggles: [Choice] = [.inherited, .yes, .no]
        static let asymmetric = toggles + [.always]
        let original: ContactPreferences
        var reactions: Choice
        var timedMessages: Choice
        var fullDelete: Choice
        var voice: Choice
        var calls: Choice

        init(_ value: ContactPreferences) {
            original = value
            reactions = value.reactions.choice
            timedMessages = value.timedMessages.choice
            fullDelete = value.fullDelete?.choice ?? .unknown
            voice = value.voice?.choice ?? .unknown
            calls = value.calls?.choice ?? .unknown
        }

        var changed: Bool {
            reactions != original.reactions.choice || timedMessages != original.timedMessages.choice ||
            fullDelete != (original.fullDelete?.choice ?? .unknown) ||
            voice != (original.voice?.choice ?? .unknown) || calls != (original.calls?.choice ?? .unknown)
        }

        func command(current: ContactPreferences?, profile: [String: String]) throws -> [String: String] {
            guard changed, let current, current.editable, current == original,
                  Self.toggles.contains(timedMessages), Self.asymmetric.contains(reactions),
                  profile["op"] == "profile", profile["sharing"] == nil,
                  let name = profile["name"], ProfileName.valid(name) else { throw PairedFailure.refused }
            var request = [
                "op": "contact_preferences", "name": name,
                "expected_reactions": current.reactions.choice.rawValue,
                "expected_timed_messages": current.timedMessages.choice.rawValue,
                "reactions": reactions.rawValue, "timed_messages": timedMessages.rawValue
            ]
            request["image"] = profile["image"]
            request["bio"] = profile["bio"]
            request["description"] = profile["description"]
            for (key, saved, selected) in [("voice", current.voice, voice), ("calls", current.calls, calls),
                                            ("full_delete", current.fullDelete, fullDelete)] {
                guard let saved else {
                    if selected != .unknown { throw PairedFailure.refused }
                    continue
                }
                guard Self.asymmetric.contains(selected) else { throw PairedFailure.refused }
                request["expected_" + key] = saved.choice.rawValue
                request[key] = selected.rawValue
            }
            return request
        }
    }
}
