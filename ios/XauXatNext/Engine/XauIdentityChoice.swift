import Foundation

// 370, Shared/Views/UserSettings/{UserProfilesView,HiddenProfileView}.swift.
// Only visible identities count towards the list. Losing Plus must never
// remove access to a previously created or protected identity.
enum XauIdentityChoice: Sendable {
    case create(String)
    case select(UUID)
    case protect(UUID, String)
    case open(UUID, String)
    case unprotect(UUID, String)

    var requiresPIN: Bool {
        switch self {
        case .create, .protect, .unprotect: return true
        case .select, .open: return false
        }
    }

    static func validPassword(_ value: String) -> Bool {
        !value.isEmpty && value == value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func permitted(visible: [UUID], access: XauPlusAccess) -> Bool {
        guard !visible.isEmpty else { return false }
        switch self {
        case .create: return access.isAuthorized(for: .multipleIdentities)
        case let .select(id): return visible.contains(id)
        case let .protect(id, password):
            return access.isAuthorized(for: .protectedProfiles) && visible.count > 1
                && visible.contains(id) && Self.validPassword(password)
        case let .open(id, password), let .unprotect(id, password):
            return !visible.contains(id) && Self.validPassword(password)
        }
    }
}
