import XCTest
import Foundation
@testable import XauXatNext

final class ContactPreferencesTests: XCTestCase {
    func testExtendedFeaturesBindTheirCurrentPermission() throws {
        let json = """
        {"editable":true,
         "reactions":{"choice":"default","peer":"always","for_user":true,"for_contact":false},
         "timed_messages":{"choice":"no","peer":"unknown","for_user":false,"for_contact":false},
         "voice":{"choice":"yes","peer":"no","for_user":false,"for_contact":false},
         "calls":{"choice":"always","peer":"no","for_user":false,"for_contact":true},
         "full_delete":{"choice":"default","peer":"always","for_user":true,"for_contact":false}}
        """
        func read(_ raw: String) throws -> ContactPreferences {
            try JSONDecoder().decode(ContactPreferences.self, from: Data(raw.utf8))
        }
        let current = try read(json)
        XCTAssertEqual(current.voice?.forUser, false)
        XCTAssertEqual(current.calls?.forContact, true)
        XCTAssertEqual(current.fullDelete?.forUser, true)
        var editor = ContactPreferences.Edit(current)
        editor.fullDelete = .always
        editor.voice = .inherited
        editor.calls = .no
        let profile = ["op":"profile", "name":"Ana"]
        let request = try editor.command(current: current, profile: profile)
        XCTAssertEqual(request["voice"], "default")
        XCTAssertEqual(request["expected_voice"], "yes")
        XCTAssertEqual(request["calls"], "no")
        XCTAssertEqual(request["expected_calls"], "always")
        XCTAssertEqual(request["full_delete"], "always")
        XCTAssertEqual(request["expected_full_delete"], "default")
        let changed = try read(json.replacingOccurrences(of: "always", with: "no"))
        XCTAssertThrowsError(try editor.command(current: changed, profile: profile))
    }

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
