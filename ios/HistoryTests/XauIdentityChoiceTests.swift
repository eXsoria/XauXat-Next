import XCTest
@testable import XauXatNext

final class XauIdentityChoiceTests: XCTestCase {
    func testPlanAndVisibilityAreIndependentOfProtectedIdentityAccess() throws {
        let free = XauPlusAccess(includedInBuild: false, status: .notPurchased)
        let beta = XauPlusAccess(includedInBuild: true, status: .notPurchased)
        let expired = XauPlusAccess(includedInBuild: false, status: .expired(.distantPast))
        let first = UUID(), second = UUID(), token = UUID()
        let password = UUID().uuidString
        let create = XauIdentityChoice.create("Outro")
        let protect = XauIdentityChoice.protect(first, password)
        XCTAssertFalse(create.permitted(visible: [first], access: free))
        XCTAssertTrue(create.permitted(visible: [first], access: beta))
        XCTAssertFalse(protect.permitted(visible: [first], access: beta))
        XCTAssertFalse(protect.permitted(visible: [first, second], access: expired))
        XCTAssertTrue(protect.permitted(visible: [first, second], access: beta))
        XCTAssertFalse(XauIdentityChoice.protect(first, " ").permitted(visible: [first, second], access: beta))
        for plan in [free, beta, expired] {
            XCTAssertTrue(XauIdentityChoice.select(first).permitted(visible: [first], access: plan))
            XCTAssertFalse(XauIdentityChoice.select(token).permitted(visible: [first], access: plan))
            XCTAssertTrue(XauIdentityChoice.open(token, password).permitted(visible: [first], access: plan))
            XCTAssertTrue(XauIdentityChoice.unprotect(token, password).permitted(visible: [first], access: plan))
        }
        let lock = ProfilePINRecord(salt: Data(repeating: 1, count: 16), sealed: Data([1]))
        let legacy = ProfilePINStorage(lock: lock, rotated: false)
        let new = ProfilePINStorage(lock: lock, rotated: true, identities: true)
        for value in [ProfileAccounts(primary: new), ProfileAccounts(primary: legacy, alternate:
            ProfilePINStorage(lock: .init(salt: Data(repeating: 2, count: 16), sealed: Data([2])),
                              rotated: true, identities: true))] {
            let bytes = try JSONEncoder().encode(value)
            XCTAssertEqual(try JSONDecoder().decode(ProfileAccounts.self, from: bytes), value)
            XCTAssertThrowsError(try JSONDecoder().decode(ProfilePINRecord.self, from: bytes))
        }
    }
}
