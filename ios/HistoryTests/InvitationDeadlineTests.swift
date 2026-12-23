import Foundation
import XCTest
@testable import XauXatNext

final class InvitationDeadlineTests: XCTestCase {
    func testAbsoluteDeadlineForAllChoices() {
        let now = Date(timeIntervalSince1970: 1_000.9)
        let custom = Date(timeIntervalSince1970: 10_000.1)
        let ends = XauInviteLifetime.allCases.map { $0.deadline(custom: custom, now: now) }
        XCTAssertEqual(ends, [nil, 1_900, 4_600, 87_400, 605_800, 10_000])
    }

    func testSnapshotDeadlineOnlyDuringAnOpenOfferOrUnsentConfirmation() throws {
        func read(_ phase: String, pending: Bool = false, deadline: Int? = 10_000,
                  expired: Bool = false) throws -> PairedSnapshot {
            var value: [String: Any] = ["phase": phase, "rows": [], "name": "", "confirmation_pending": pending,
                                        "link": phase == "inviting" ? "simplex:/invitation#/fixture" : ""]
            if let deadline { value["invite_expires_at"] = deadline }
            if expired {
                value["invite_expired"] = true
                value["revocation_pending"] = true
            }
            return try PairedSnapshot(data: JSONSerialization.data(withJSONObject: value))
        }
        XCTAssertNil(try read("inviting", deadline: nil).inviteExpiresAt)
        let end = Date(timeIntervalSince1970: 10_000)
        XCTAssertEqual(try read("inviting").inviteExpiresAt, end)
        XCTAssertEqual(try read("consent").inviteExpiresAt, end)
        XCTAssertEqual(try read("joining", pending: true).inviteExpiresAt, end)
        XCTAssertThrowsError(try read("joining"))
        XCTAssertThrowsError(try read("active"))
        XCTAssertThrowsError(try read("consent", deadline: -1))
        XCTAssertTrue(try read("invalidated", deadline: nil, expired: true).inviteExpired)
    }
}
