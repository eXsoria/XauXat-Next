// Local presentation state for XauXat Next. No account registration or persistence.
import SwiftUI
import UIKit

struct AccountProfile: Identifiable {
    let id = UUID()
    var name: String
    var description = ""
    var avatar: UIImage?
    var delivery: AccountDelivery = .off
}

@MainActor
final class AccountSession: ObservableObject {
    static let shared = AccountSession()
    @Published private(set) var profiles: [AccountProfile]
    @Published private(set) var currentID: UUID
    @Published var appLock = DemoAccess()
    @Published private(set) var locked = false
    @Published private(set) var alternate = false

    @Published private(set) var pendingInvite: DemoInviteLink?

    func queueInvite(_ url: URL) {
        guard pendingInvite == nil, let link = DemoInviteLink(url, profile: currentID, alternate: alternate) else { return }
        pendingInvite = link
    }

    func cancelInvite(_ link: DemoInviteLink) {
        if pendingInvite?.id == link.id { pendingInvite = nil }
    }

    func invitation(_ link: DemoInviteLink) -> PeopleInvite? {
        guard pendingInvite?.id == link.id, let inbox = inboxes[currentID] else { return nil }
        return link.invitation(in: inbox, profile: currentID, alternate: alternate, locked: locked)
    }

    func acceptInvite(_ link: DemoInviteLink, code: String) {
        guard var request = pendingInvite, request.id == link.id, request.result == nil,
              var inbox = inboxes[currentID] else { return }
        request.accept(in: &inbox, code: code, profile: currentID, alternate: alternate, locked: locked)
        guard request.result != nil else { return }
        pendingInvite = request
        inboxes[currentID] = inbox
    }

    // Snapshots hold only synthetic state. Never merge histories across environments.
    private struct Snapshot {
        var profiles: [AccountProfile]
        var currentID: UUID
        var inboxes: [UUID: DemoInbox]
        var hidden: [UUID: String]

        static func empty() -> Self {
            let profile = AccountProfile(name: "XauXat")
            let inbox = DemoInbox(vaultInvitationPending: false, threads: [])
            return Snapshot(profiles: [profile], currentID: profile.id, inboxes: [profile.id: inbox], hidden: [:])
        }
    }

    private var inactive: Snapshot?
    private var activeLock: DemoAccess { alternate ? appLock.forAlternateProfile() : appLock }

    func suspend() {
        pendingInvite = nil
        locked = appLock.has(.app)
        leaveProtectedProfile()
    }

    func unlock(_ result: DemoAccess.Result) {
        guard locked else { return }
        let switching: Bool
        switch result {
        case .ok: switching = alternate
        case .decoy: switching = !alternate
        case .duress:
            guard appLock.promoteAlternate() else { return }
            switching = !alternate
        default: return
        }
        if switching || result == .duress { pendingInvite = nil }
        if switching {
            let next = inactive ?? Snapshot.empty()
            inactive = Snapshot(profiles: profiles, currentID: currentID, inboxes: inboxes, hidden: hidden)
            profiles = next.profiles
            inboxes = next.inboxes
            hidden = next.hidden
            currentID = next.currentID
        }
        alternate = result == .decoy
        if result == .duress { inactive = nil }
        notice = nil
        let gate = activeLock
        inboxes[currentID]?.access.adoptAppLock(from: gate)
        locked = false
    }

    var linkedArchiveExists: Bool { inboxes.values.contains { $0.access.linkedArchive } }

    @Published private var inboxes: [UUID: DemoInbox]
    @Published private var hidden: [UUID: String] = [:]
    @Published var notice: XauXatRelayNotice.Level?
    @Published var icon = XauXatThemeMode.system

    private init() {
        let profile = AccountProfile(name: "XauXat")
        profiles = [profile]
        currentID = profile.id
        inboxes = [profile.id: DemoInbox()]
    }

    var current: AccountProfile {
        // The current profile always exists. No deletion of active identities.
        profiles.first { $0.id == currentID }!
    }

    static func validName(_ name: String) -> Bool {
        // Comportamento de mkValidName em Commands.hs, 141caa446, para nomes já aparados.
        let scalars = name.unicodeScalars
        guard (1...50).contains(scalars.count), scalars.last != " " else { return false }
        let prohibited = ".,;/\\#@'\"\u{60}~".unicodeScalars
        var first = true
        var space = false
        var punctuation = false
        for scalar in scalars {
            guard !prohibited.contains(scalar) else { return false }
            switch scalar.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter,
                 .otherLetter, .decimalNumber, .otherSymbol:
                punctuation = false
            case .currencySymbol, .mathSymbol:
                if first { return false }
                punctuation = false
            case .nonspacingMark, .spacingMark, .enclosingMark:
                if first || space || punctuation { return false }
            case .connectorPunctuation, .dashPunctuation, .otherPunctuation:
                if first || punctuation { return false }
                punctuation = true
            default:
                guard scalar == " ", !first, !space else { return false }
            }
            first = false
            space = scalar == " "
        }
        return true
    }

    func finish(name: String, mode: AccountDelivery, pin: String) {
        guard Self.validName(name), profiles.count == 1 else { return }
        guard appLock.set(pin, for: .app) else { return }
        let gate = appLock
        inboxes[currentID]?.access.adoptAppLock(from: gate)
        profiles[0].name = name
        profiles[0].delivery = mode
    }

    func available(_ name: String, editing id: UUID?) -> Bool {
        Self.validName(name) && !profiles.contains {
            $0.id != id && $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
        }
    }

    func save(_ profile: AccountProfile) {
        guard available(profile.name, editing: profile.id) else { return }
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            guard currentID == profile.id else { return }
            profiles[index] = profile
        } else {
            profiles.append(profile)
            inboxes[profile.id] = DemoInbox()
        }
    }

    var visibleCount: Int { profiles.count - hidden.count }

    func visible(_ profile: AccountProfile, query: String) -> Bool {
        guard let example = hidden[profile.id] else {
            return query.isEmpty || profile.name.localizedStandardContains(query)
        }
        return profile.id == currentID || query == example
    }

    func isProtected(_ id: UUID) -> Bool { hidden[id] != nil }

    func toggleProtection(_ id: UUID, example: String) -> Bool {
        guard profiles.contains(where: { $0.id == id }), !example.isEmpty,
              example == example.trimmingCharacters(in: .whitespacesAndNewlines) else { return false }
        if let existing = hidden[id] {
            guard existing == example else { return false }
            hidden.removeValue(forKey: id)
        } else {
            guard visibleCount > 1, !hidden.values.contains(example) else { return false }
            hidden[id] = example
        }
        return true
    }

    func leaveProtectedProfile() {
        if isProtected(currentID), let other = profiles.first(where: { !isProtected($0.id) }) {
            select(other.id)
        }
    }

    func select(_ id: UUID, example: String = "") {
        guard profiles.contains(where: { $0.id == id }), inboxes[id] != nil else { return }
        guard hidden[id] == nil || hidden[id] == example else { return }
        guard id != currentID, var destination = inboxes[id] else { return }
        pendingInvite = nil
        locked = appLock.has(.app)
        destination.access.adoptAppLock(from: activeLock)
        inboxes[id] = destination
        notice = nil
        currentID = id
    }

    func setDelivery(_ mode: AccountDelivery, for id: UUID) {
        guard currentID == id, let index = profiles.firstIndex(where: { $0.id == id }) else { return }
        profiles[index].delivery = mode
    }

    func inbox(for id: UUID) -> Binding<DemoInbox> {
        // Capture the original owner. Late updates from a dismissed screen cannot
        // overwrite another identity's history after a switch.
        Binding(get: { self.inboxes[id] ?? DemoInbox(vaultInvitationPending: false, threads: []) }, set: { value in
            guard !self.locked, self.currentID == id else { return }
            if !self.alternate {
                self.appLock.adoptAppLock(from: value.access)
                if !value.access.has(.decoy) { self.inactive = nil }
            }
            self.inboxes[id] = value
        })
    }
}
