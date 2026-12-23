// XauXat 370, AppGroup.swift, SimpleXApp.swift and SimpleXAPI.swift.
// See ios/NOTICE.md and LICENSE.reference.
import Foundation

enum XauXatPlusConfiguration {
    static let includedInBuild = true
    static let fallbackProductID = "pt.exsoria.xauxat.plus.monthly"

    static var productID: String {
        #if DEBUG
        if let test = ProcessInfo.processInfo.environment["XAUXAT_PLUS_PRODUCT_ID"], !test.isEmpty { return test }
        #endif
        if let configured = Bundle.main.object(forInfoDictionaryKey: "XauXatPlusProductID") as? String,
           !configured.isEmpty, !configured.contains("$(") { return configured }
        return fallbackProductID
    }
}

enum XauXatPlusFeature: String, CaseIterable, Sendable {
    case decoyPIN, duressPIN, conversationLock, hiddenChats, protectedProfiles
    case pressToPreview, codeLockedContent, advancedVoiceMasking, realTimeVoiceMasking
    case advancedContactInvites, multipleIdentities, multipleVaults, sharedVaults
    case largeGroups, secureGroupAccess, oneTimeGroupInvites
}

/// An existing archive, PIN or lock must remain usable after a plan change.
/// Only extending protection to a new conversation requires current access.
enum XauProtectionAction {
    case configureArchive(existing: Bool)
    case archive(hiding: Bool)
    case lock(creating: Bool)
    case open

    func allowed(by plan: XauPlusAccess) -> Bool {
        switch self {
        case .configureArchive(let existing): existing || plan.isAuthorized(for: .hiddenChats)
        case .archive(let hiding): !hiding || plan.isAuthorized(for: .hiddenChats)
        case .lock(let creating): !creating || plan.isAuthorized(for: .conversationLock)
        case .open: true
        }
    }
}

enum XauXatPlusStatus: Equatable, Sendable {
    case checking, notPurchased, unverified, unavailable
    case active(expiresAt: Date?, willAutoRenew: Bool?)
    case expired(Date)
    case revoked(Date)

    var grantsAccess: Bool {
        if case .active = self { return true }
        return false
    }
}

/// A fact from StoreKit, stripped of customer, transaction and receipt data.
/// Never decode an entitlement or the build flag from a local preference.
struct XauPlusRecord: Sendable {
    let productID: String
    let verified: Bool
    var autoRenewable = true
    var upgraded = false
    var expiresAt: Date?
    var revokedAt: Date?
    var willAutoRenew: Bool?
}

struct XauPlusAccess: Equatable, Sendable {
    enum Restore: Equatable, Sendable { case restored, noneFound, unavailable, cancelled }

    let includedInBuild: Bool
    let status: XauXatPlusStatus

    var hasAccess: Bool { includedInBuild || status.grantsAccess }

    // Called after App Store sync. Included access is never a purchase.
    var restoration: Restore {
        switch status {
        case .active: return .restored
        case .notPurchased, .expired, .revoked: return .noneFound
        case .unavailable, .unverified, .checking: return .unavailable
        }
    }

    /// The plan authorizes new operations. Existing profiles, locks,
    /// archives, PINs and stored files are never migrated on a transition.
    func isAuthorized(for feature: XauXatPlusFeature) -> Bool { hasAccess }

    // Both ceilings include the creator. This is a local invitation
    // decision and never changes the capacity needed to read a group.
    static let freeGroupMembers = 20
    static let plusGroupMembers = 100
    var groupMemberLimit: Int {
        isAuthorized(for: .largeGroups) ? Self.plusGroupMembers : Self.freeGroupMembers
    }
    static let freeVaultFiles = 5

    static func resolve(productID: String, current: [XauPlusRecord], latest: XauPlusRecord?,
                        productAvailable: Bool, now: Date) -> XauXatPlusStatus {
        let matches = current.filter { $0.productID == productID }
        if let active = matches.first(where: { $0.verified && $0.autoRenewable && !$0.upgraded && $0.revokedAt == nil }) {
            // currentEntitlements includes billing grace. A prior expiry date
            // and disabling auto-renewal are not grounds for early revocation.
            return .active(expiresAt: active.expiresAt, willAutoRenew: active.willAutoRenew)
        }
        if matches.contains(where: { !$0.verified }) { return .unverified }
        if let revoked = matches.compactMap(\.revokedAt).max() { return .revoked(revoked) }
        // History explains the outcome but can never grant access.
        guard let latest, latest.productID == productID else {
            return productAvailable ? .notPurchased : .unavailable
        }
        guard latest.verified else { return .unverified }
        if let date = latest.revokedAt { return .revoked(date) }
        if let date = latest.expiresAt, date <= now { return .expired(date) }
        return .notPurchased
    }
}
