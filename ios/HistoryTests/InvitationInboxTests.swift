import Foundation
import XCTest
@testable import XauXatNext

final class InvitationInboxTests: XCTestCase {
    let url = "simplex:/invitation#/?v=8&smp=smp%3A%2F%2Fchat.invalid%2Fone%23%2F%3Fv%3D4&e2e=test%252B"

    func testColdStartWaitsForUnlockAndKeepsOriginalBytes() throws {
        var inbox = InvitationInbox()
        let account = UUID()
        inbox.receive(url, owner: nil, now: 1)
        let first = try XCTUnwrap(inbox.pendingID)
        inbox.receive("simplex:/i#unrelated", owner: account, now: 2)
        XCTAssertEqual(inbox.take(first, for: account, now: 3), url)
        XCTAssertNil(inbox.take(first, for: account, now: 4))
        inbox.receive(url, owner: account, now: 4)
        XCTAssertNil(inbox.pendingID)
        inbox.receive(url, owner: account, now: 10)
        XCTAssertNotNil(inbox.pendingID)
    }

    func testRejectsForeignAccountOldEntryAndOtherSchemes() throws {
        var inbox = InvitationInbox()
        let account = UUID()
        for input in ["https://example.invalid", "file:///test", "simplex://example.invalid",
                      "simplex:/a\n", "simplex:/" + String(repeating: "a", count: 16_384)] {
            inbox.receive(input, owner: account)
            XCTAssertNil(inbox.pendingID)
        }
        inbox.receive(url, owner: account, now: 1)
        let first = try XCTUnwrap(inbox.pendingID)
        XCTAssertNil(inbox.take(first, for: UUID(), now: 2))
        XCTAssertNil(inbox.pendingID)
        inbox.receive(url, owner: account, now: 3)
        let second = try XCTUnwrap(inbox.pendingID)
        XCTAssertNil(inbox.take(first, for: account, now: 4))
        XCTAssertNil(inbox.take(second, for: account, now: 303))
    }
}
