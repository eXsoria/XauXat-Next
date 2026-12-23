import Foundation
import XCTest
@testable import XauXatNext

final class IssuedInviteTests: XCTestCase {
    func testProtectedQRContainsOnlyTheEnvelopeAndOpensWithTheSavedCode() async throws {
        let owner = UUID()
        let id = String(repeating: "A", count: 32)
        let key = String(repeating: "A", count: 43)
        let onion = String(repeating: "b", count: 56) + ".onion"
        let link = "simplex:/i#\(id)/\(key)?h=\(onion)&p=443&c=\(key)"
        let end = Int64(Date().timeIntervalSince1970) + 3600
        let draft = try XauInviteAccess.draft(owner: owner)
        let request = XauInviteGuard.Outbound(owner: owner, position: 1, material: link, expiresAt: end, access: .messages)
        let permit = ProfilePermit()
        let issued = try await XauInviteAccess.shared.seal(request, code: draft.code, permit: permit)
        XCTAssertLessThanOrEqual(issued.link.utf8.count, 2953)
        XCTAssertFalse(issued.link.contains(link))
        let challenge = try XauInviteGuard(issued.link, owner: UUID())
        let result = try await XauInviteAccess.shared.unlock(challenge, code: draft.code, permit: permit)
        XCTAssertTrue(result.link == link)
        XCTAssertEqual(result.expiresAt, end)
        XCTAssertEqual(result.access, .messages)
    }
}
