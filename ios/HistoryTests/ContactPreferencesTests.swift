import XCTest
import Foundation
@testable import XauXatNext

final class ContactPreferencesTests: XCTestCase {
    func testChoicesAreExplicitAndRetainTheProfileAndExpectedValues() throws {
        let json = """
        {"editable":true,
         "reactions":{"choice":"default","peer":"always","for_user":true,"for_contact":false},
         "timed_messages":{"choice":"no","peer":"unknown","for_user":false,"for_contact":false}}
        """
        func read(_ raw: String) throws -> ContactPreferences {
            try JSONDecoder().decode(ContactPreferences.self, from: Data(raw.utf8))
        }
        let value = try read(json)
        XCTAssertTrue(value.reactions.forUser)
        XCTAssertFalse(value.reactions.forContact)
        XCTAssertEqual(value.timedMessages.peer, .unknown)
        var editor = ContactPreferences.Edit(value)
        let profile = ["op":"profile", "name":"Ana", "image":"imagem"]
        XCTAssertFalse(editor.changed)
        XCTAssertThrowsError(try editor.command(current: value, profile: profile))
        editor.reactions = .always
        editor.timedMessages = .inherited
        let request = try editor.command(current: value, profile: profile)
        XCTAssertEqual(request, ["op":"contact_preferences", "name":"Ana", "image":"imagem",
                                 "expected_reactions":"default", "expected_timed_messages":"no",
                                 "reactions":"always", "timed_messages":"default"])
        let changed = try read(json.replacingOccurrences(of: "always", with: "no"))
        XCTAssertThrowsError(try editor.command(current: changed, profile: profile))
        XCTAssertThrowsError(try editor.command(current: nil, profile: profile))
        XCTAssertThrowsError(try editor.command(current: value,
            profile: ["op":"profile", "name":"Incógnito", "sharing":"private"]))
        let blocked = try read(json.replacingOccurrences(of: "\"editable\":true", with: "\"editable\":false"))
        var locked = ContactPreferences.Edit(blocked)
        locked.reactions = .no
        XCTAssertThrowsError(try locked.command(current: blocked, profile: profile))
        editor.timedMessages = .always
        XCTAssertThrowsError(try editor.command(current: value, profile: profile))
    }
}
