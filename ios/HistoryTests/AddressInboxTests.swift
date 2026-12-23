import XCTest
@testable import XauXatNext

final class AddressInboxTests: XCTestCase {
    func testOnlyPersistedRequestsCanBeSelectedAndRevocationCannotTargetANewAddress() throws {
        let id = Data(repeating: 1, count: 32).base64EncodedString()
        let first = Data(repeating: 2, count: 32).base64EncodedString()
        let second = Data(repeating: 3, count: 32).base64EncodedString()
        let link = "simplex:/contact#/?v=7-8&smp=smp%3A%2F%2Fexample.invalid%2Fqueue"
        var wire: [String: Any] = ["phase": "absent", "requests": []]
        func read() throws -> AddressInbox {
            try .read(JSONSerialization.data(withJSONObject: wire))
        }
        XCTAssertEqual(try read().command(for: .create), ["op":"address_create"])
        wire["id"] = id
        wire["link"] = link
        XCTAssertThrowsError(try read())
        wire["phase"] = "active"
        wire["requests"] = [["id": first, "name": "Pessoa"], ["id": second, "name": "Pessoa"]]
        let live = try read()
        XCTAssertNil(live.command(for: .create))
        XCTAssertEqual(live.command(for: .decline(first)), ["op":"address_decline", "id":first])
        XCTAssertNil(live.command(for: .decline(id)))
        XCTAssertEqual(live.command(for: .delete(id)), ["op":"address_delete", "id":id])
        XCTAssertNil(live.command(for: .revoke(id)))
        wire["requests"] = [["id": first, "name": "A"], ["id": first, "name": "B"]]
        XCTAssertThrowsError(try read())
        wire["phase"] = "revoking"
        wire["link"] = nil
        XCTAssertThrowsError(try read())
        wire["requests"] = []
        XCTAssertEqual(try read().command(for: .revoke(id)), ["op":"address_revoke"])
        XCTAssertNil(try read().command(for: .decline(first)))
        wire["id"] = second
        XCTAssertNil(try read().command(for: .revoke(id)))
    }
}
