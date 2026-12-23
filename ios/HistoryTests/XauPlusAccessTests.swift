import Foundation
import XCTest
@testable import XauXatNext

final class XauPlusAccessTests: XCTestCase {
    func testPlanChangesPreserveArchiveAccessRecoveryAndExistingLocks() {
        let included = XauPlusAccess(includedInBuild: true, status: .unavailable)
        let expired = XauPlusAccess(includedInBuild: false, status: .expired(.distantPast))
        let newActions: [XauProtectionAction] = [
            .configureArchive(existing: false), .archive(hiding: true), .lock(creating: true)
        ]
        let existing: [XauProtectionAction] = [
            .configureArchive(existing: true), .archive(hiding: false), .lock(creating: false), .open
        ]
        XCTAssertTrue((existing + newActions).allSatisfy { $0.allowed(by: included) })
        XCTAssertTrue(existing.allSatisfy { $0.allowed(by: expired) })
        XCTAssertFalse(newActions.contains { $0.allowed(by: expired) })
    }

    func testIncludedBetaAndVerifiedSubscriptionTransitions() {
        let id = XauXatPlusConfiguration.fallbackProductID
        XCTAssertEqual(id, "pt.exsoria.xauxat.plus.monthly")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let before = now.addingTimeInterval(-86_400)
        let after = now.addingTimeInterval(86_400)
        func access(_ records: [XauPlusRecord], latest: XauPlusRecord? = nil,
                    included: Bool = false, catalog: Bool = true) -> XauPlusAccess {
            let status = XauPlusAccess.resolve(productID: id, current: records, latest: latest,
                                               productAvailable: catalog, now: now)
            return XauPlusAccess(includedInBuild: included, status: status)
        }
        let free = access([])
        XCTAssertFalse(free.hasAccess)
        XCTAssertEqual(free.groupMemberLimit, 20)
        XCTAssertEqual(XauPlusAccess.freeVaultFiles, 5)
        let beta = access([], included: true)
        XCTAssertTrue(beta.hasAccess)
        XCTAssertEqual(beta.restoration, .noneFound)
        for feature in XauXatPlusFeature.allCases {
            XCTAssertTrue(beta.isAuthorized(for: feature))
            XCTAssertFalse(free.isAuthorized(for: feature))
        }

        let purchase = XauPlusRecord(productID: id, verified: true, expiresAt: after, willAutoRenew: false)
        XCTAssertTrue(access([purchase], catalog: false).hasAccess)
        XCTAssertEqual(access([purchase]).status, .active(expiresAt: after, willAutoRenew: false))
        XCTAssertEqual(access([purchase]).restoration, .restored)
        XCTAssertEqual(access([purchase]).groupMemberLimit, 100)
        XCTAssertFalse(access([], latest: purchase).hasAccess)
        XCTAssertFalse(access([.init(productID: "other", verified: true)]).hasAccess)
        XCTAssertFalse(access([.init(productID: id, verified: true, autoRenewable: false)]).hasAccess)
        XCTAssertFalse(access([.init(productID: id, verified: true, upgraded: true)]).hasAccess)
        let grace = XauPlusRecord(productID: id, verified: true, expiresAt: before)
        XCTAssertTrue(access([grace]).hasAccess)
        XCTAssertEqual(access([], latest: grace).status, .expired(before))
        let revoked = XauPlusRecord(productID: id, verified: true, expiresAt: after, revokedAt: before)
        XCTAssertFalse(access([revoked]).hasAccess)
        XCTAssertEqual(access([], latest: revoked).status, .revoked(before))
        XCTAssertTrue(access([], latest: revoked, included: true).hasAccess)
        let invalid = XauPlusRecord(productID: id, verified: false, expiresAt: after)
        XCTAssertFalse(access([invalid]).hasAccess)
        XCTAssertEqual(access([], latest: invalid).status, .unverified)
        XCTAssertEqual(access([invalid], included: true).restoration, .unavailable)
        XCTAssertEqual(access([], catalog: false).status, .unavailable)
        let renewal = XauPlusRecord(productID: id, verified: true, expiresAt: after, willAutoRenew: true)
        XCTAssertEqual(access([renewal]).status, .active(expiresAt: after, willAutoRenew: true))
        XCTAssertEqual(access([renewal]).restoration, .restored)
    }
}
