import Foundation
import XCTest
@testable import XauXatNext

final class ContactRouteTests: XCTestCase {
    let host = String(repeating: "a", count: 56) + ".onion"

    private func view(_ changes: [String: Any] = [:]) throws -> ContactRoute {
        let wire: [String: Any] = ["agent_version": 8, "pq_enabled": true, "verified": false,
            "confirmation_pending": false, "tor_ready": true, "subscribed": true,
            "receiving": [host], "sending": [host + ":443"], "switch_state": "idle",
            "can_switch": false, "can_abort": false]
        return try ContactRoute.read(JSONSerialization.data(withJSONObject: wire.merging(changes) { _, rhs in rhs }))
    }

    func testStatusAndSessionAreIndependent() throws {
        let active = try view()
        XCTAssertTrue(active.pqEnabled)
        XCTAssertEqual(active.receiving, [host])
        XCTAssertEqual(active.sending, [host + ":443"])
        let offline = try view(["tor_ready": false, "subscribed": false, "verified": true])
        XCTAssertTrue(offline.verified)
        XCTAssertNotEqual(active.network, offline.network)
        let pending = try view(["subscribed": false])
        XCTAssertNotEqual(pending.network, active.network)
        XCTAssertNotEqual(pending.network, offline.network)
        XCTAssertThrowsError(try view(["tor_ready": false]))
    }

    func testNeverOffersQueueLinksOrUnsupportedCommands() throws {
        for value in ["smp://private@" + host, host + "/queue", host + ":0", host + ":70000",
                      host + ":443:80", host + "\n", "example.org"] {
            XCTAssertThrowsError(try view(["receiving": [value]]))
        }
        XCTAssertThrowsError(try view(["sending": []]))
        XCTAssertThrowsError(try view(["can_switch": true]))
        XCTAssertThrowsError(try view(["can_abort": true]))
        XCTAssertThrowsError(try view(["switch_state": "unrecognized"]))
    }
}
