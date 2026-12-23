import Foundation
import XCTest
@testable import XauXatNext

final class IncognitoTests: XCTestCase {
    func testIncognitoExplicitlyOptsOutOfPhotographAndProfileUpdates() throws {
        let account = "Marta"
        let choice = ContactIncognito.generate(excluding: account)
        XCTAssertTrue(ProfileName.valid(choice.name))
        XCTAssertNotEqual(choice.name, account)
        XCTAssertEqual(choice.fields, ["sharing": "private", "name": choice.name])
        XCTAssertNil(choice.fields["image"])
        XCTAssertFalse(ContactIncognito.disclosure(name: choice.name).contains(account))
        XCTAssertTrue(ProfilePublication.authorized(choice.fields, approved: choice.fields))
    }

    func testNewChoiceAndOrdinaryProfileNeedFreshConsent() {
        let initial = ContactIncognito.generate(excluding: "Marta")
        let next = ContactIncognito.generate(excluding: "Marta", previous: initial.name)
        XCTAssertNotEqual(next.name, initial.name)
        XCTAssertFalse(ProfilePublication.authorized(next.fields, approved: initial.fields))
        XCTAssertFalse(ProfilePublication.authorized(["name": "Marta"], approved: initial.fields))
        XCTAssertFalse(ProfilePublication.authorized(["name": initial.name, "image": "photo"], approved: initial.fields))
    }

    func testSeparateChoicesForTwoInvitationSlots() throws {
        let a = DirectIdentity(environment: UUID(), profile: UUID(), conversation: UUID())
        let b = DirectIdentity(environment: a.environment, profile: a.profile, conversation: UUID())
        let first = ContactIncognitoStore(a)
        let second = ContactIncognitoStore(b)
        defer { try? first.write(nil); try? second.write(nil) }
        let value = ContactIncognito.generate(excluding: "Marta")
        try first.write(value)
        XCTAssertEqual(try ContactIncognitoStore(a).load(), value)
        XCTAssertNil(try second.load())
        let other = ContactIncognito.generate(excluding: value.name)
        try second.write(other)
        try first.write(nil)
        XCTAssertNil(try first.load())
        XCTAssertEqual(try second.load(), other)
        XCTAssertThrowsError(try second.write(ContactIncognito(name: "")))
        XCTAssertEqual(try second.load(), other)
    }
}
