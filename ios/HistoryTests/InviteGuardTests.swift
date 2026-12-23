import Foundation
import XCTest
@testable import XauXatNext

final class InviteGuardTests: XCTestCase {
    let owner = UUID()
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testInvitePermissionsMustAllowAtLeastOneAction() throws {
        XCTAssertNil(XauInvitePermissions.checked(messages: false, calls: false))
        for value in [XauInvitePermissions.calls, .messages, .both] {
            XCTAssertEqual(XauInvitePermissions.checked(messages: value.canMessage, calls: value.canCall), value)
            let data = try JSONEncoder().encode(value)
            XCTAssertEqual(try JSONDecoder().decode(XauInvitePermissions.self, from: data), value)
        }
    }

    func testProtectedIssuerUsesSeparateCodeAndRecognizesTheSameShortLink() throws {
        let code = try XauInviteGuard.displayCode(Array(UInt8(0)..<12))
        XCTAssertEqual(code, "2345-6789-ABCD")
        XCTAssertEqual(try XauInviteGuard.normalize(code), "23456789ABCD")
        XCTAssertThrowsError(try XauInviteGuard.displayCode([1]))
        let link = "simplex:/i#id/key?h=lab.invalid&c=pin"
        let request = XauInviteGuard.Outbound(owner: owner, position: 1, material: link, expiresAt: 1_800_000_001)
        try request.check(now: now)
        XCTAssertThrowsError(try request.check(now: now.addingTimeInterval(1)))
        XCTAssertEqual(XauInviteGuard.shortIdentity(link), "id/key")
        XCTAssertEqual(XauInviteGuard.shortIdentity(link), XauInviteGuard.shortIdentity("https://lab.invalid/i#id/key="))
        XCTAssertNil(XauInviteGuard.shortIdentity("simplex:/i#id/"))
        let alreadyWrapped = XauInviteGuard.Outbound(owner: owner, position: 1,
                                                     material: link + "?xau_invite=x", expiresAt: nil)
        XCTAssertThrowsError(try alreadyWrapped.check(now: now))
    }

    func testBoundedSignedInviteChallengeAndLocalThrottle() throws {
        func encoded(_ version: Int = 2, rounds: Int = 310_000, bytes: Int = 16) throws -> String {
            try XauInviteGuard.Envelope(version: version, kdf: "pbkdf2-sha256", iterations: rounds,
                                        salt: Data(count: bytes), sealedLink: Data(count: 47)).link()
        }
        let raw = try encoded()
        let request = try XauInviteGuard(raw, owner: owner)
        XCTAssertEqual(request.owner, owner)
        XCTAssertEqual(try XauInviteGuard.normalize("abcd-2345-efgh"), "ABCD2345EFGH")
        XCTAssertThrowsError(try XauInviteGuard.normalize("12345678901234"))
        XCTAssertThrowsError(try XauInviteGuard.normalize("ABCD-2345-EFG!"))
        for malformed in [try encoded(3), try encoded(rounds: 1), try encoded(bytes: 32), raw + "#leak",
                          raw + "&xau_group=again", raw.replacingOccurrences(of: "https://", with: "http://")] {
            XCTAssertThrowsError(try XauInviteGuard(malformed, owner: owner))
        }
        let link = "simplex:/i?xau_invite=not-a-real-invite"
        let payload = try JSONEncoder().encode(XauInviteGuard.Payload(link: link, expiresAt: 1_800_000_001))
        XCTAssertEqual(try request.payload(payload, now: now).link, link)
        XCTAssertThrowsError(try request.payload(payload, now: now.addingTimeInterval(1)))
        XCTAssertThrowsError(try request.payload(JSONEncoder().encode(XauInviteGuard.Payload(link: raw, expiresAt: nil)), now: now))
        var state = XauInviteGuard.Attempts()
        for (index, delay) in [1, 2, 4, 8, 16, 32, 60, 60].enumerated() {
            let time = now.addingTimeInterval(Double(index * 70))
            XCTAssertEqual(try state.reserve(at: time), delay)
            XCTAssertThrowsError(try state.reserve(at: time))
            state = try JSONDecoder().decode(XauInviteGuard.Attempts.self, from: JSONEncoder().encode(state))
        }
        state.expire()
        XCTAssertThrowsError(try state.reserve(at: now.addingTimeInterval(1_000)))
    }
}
