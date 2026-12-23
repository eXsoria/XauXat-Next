import Foundation
import XCTest
@testable import XauXatNext

final class ProfileDetailsTests: XCTestCase {
    func testApprovedDetailsSurviveReopenAndNeverFollowAnotherAccount() throws {
        let owner = UUID()
        let target = DirectIdentity(environment: UUID(), profile: UUID(), conversation: UUID())
        let old = ProfilePublication(account: owner, name: "Ana", photo: nil)
        let text = ProfileDetails(bio: "Olá", description: "Primeira\nsegunda")
        let edit = ProfileEdit(session: UUID(), account: owner, previousName: "Ana", current: old,
                               name: "Ana", photo: nil, recipients: [target], removeUnreadable: false,
                               confirmPhotoAgain: false, details: text)
        let saved = try ProfileDelivery(edit, replacing: nil)
        var delivery = try JSONDecoder().decode(ProfileDelivery.self, from: JSONEncoder().encode(saved))
        let profile = try delivery.publication(for: owner)
        XCTAssertThrowsError(try delivery.publication(for: UUID()))
        XCTAssertEqual(profile.details, text)
        let fields = ProfilePublication.pairing(name: "Ana", account: owner, profile: profile)
        XCTAssertEqual(fields, ["name": "Ana", "bio": text.bio, "description": text.description])
        XCTAssertFalse(ProfilePublication.authorized(fields, approved: nil))
        var changed = fields
        changed["bio"] = "Ola\u{301}"
        XCTAssertFalse(ProfilePublication.authorized(changed, approved: fields))
        XCTAssertTrue(ProfilePublication.authorized(fields, approved: fields))
        XCTAssertEqual(ProfilePublication.pairing(name: "Ana", account: UUID(), profile: profile),
                       ["name": "Ana", "sharing": "private"])
        var commands: [[String: String]] = []
        func send(_ command: [String: String]) { commands.append(command) }
        XCTAssertEqual(try delivery.advance(identity: target, legacy: false, perform: send, checkpoint: { _ in }),
                       .complete)
        XCTAssertEqual(commands, [["op": "profile", "name": "Ana", "bio": text.bio, "description": text.description]])
        let clear = ProfileEdit(session: UUID(), account: owner, previousName: "Ana", current: profile,
                                name: "Ana", photo: nil, recipients: [target], removeUnreadable: false,
                                confirmPhotoAgain: false, details: ProfileDetails())
        var removal = try ProfileDelivery(clear, replacing: delivery)
        XCTAssertEqual(try removal.advance(identity: target, legacy: false, perform: send, checkpoint: { _ in }),
                       .complete)
        XCTAssertEqual(commands.last, ["op": "profile", "name": "Ana"])
        XCTAssertTrue(ProfileDetails(bio: String(repeating: "🌙", count: 40)).validBio)
        XCTAssertFalse(ProfileDetails(bio: String(repeating: "\"", count: 81)).validBio)
        XCTAssertFalse(ProfileDetails(bio: "uma\nlinha").validBio)
        XCTAssertFalse(text.fits(image: String(repeating: "x", count: text.imageLimit + 1)))
        XCTAssertEqual(ProfileDetails.received(bio: "ok", description: "\u{202E}").bio, "ok")
        XCTAssertTrue(ProfileDetails.received(bio: "ok", description: "\u{202E}").description.isEmpty)
    }
}
