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

    func testRecoveryNeverReusesSwitchConsentOrStartsASecondSession() throws {
        let token = Data(repeating: 7, count: 32).base64EncodedString()
        let recovering = try view(["recovery_state": "interrupted", "can_recover": true, "recovery_token": token])
        XCTAssertEqual(try recovering.command(.recover), ["op":"recover_connection", "expected":token])
        XCTAssertThrowsError(try recovering.command(.start))
        XCTAssertThrowsError(try recovering.command(.abort))
        let offline = try view(["recovery_state":"interrupted", "tor_ready":false, "subscribed":false])
        XCTAssertFalse(offline.offerRecovery)
        XCTAssertThrowsError(try offline.command(.recover))
        let retry = try view(["recovery_state":"retrying"])
        XCTAssertTrue(retry.needsRefresh)
        XCTAssertThrowsError(try retry.command(.recover))
        let closed = try view(["recovery_state":"new_invitation"])
        XCTAssertNotNil(closed.status)
        XCTAssertThrowsError(try closed.command(.recover))
        XCTAssertThrowsError(try view(["can_recover":true, "recovery_state":"ok", "recovery_token":token]))
        XCTAssertThrowsError(try view(["can_recover":true, "recovery_state":"interrupted", "recovery_token":token,
                                       "switch_state":"waiting_test"]))
        XCTAssertThrowsError(try view(["can_recover":true, "recovery_state":"interrupted",
                                       "recovery_token":token, "switch_token":token]))
    }

    func testSwitchConsentUsesOnlyTheAuthorizedQueueAndPhase() throws {
        let token = Data(repeating: 3, count: 32).base64EncodedString()
        let start = try view(["can_switch": true, "switch_token": token])
        XCTAssertEqual(try start.command(.start), ["op": "switch_address", "expected": token])
        XCTAssertThrowsError(try start.command(.abort))
        XCTAssertThrowsError(try view(["switch_token": token, "can_switch": true, "subscribed": false,
                                      "tor_ready": false]))
        for state in ["waiting_key", "securing"] {
            let pending = try view(["switch_state": state, "switch_token": token, "can_abort": true,
                                    "receiving": [host, String(repeating: "b", count: 56) + ".onion"],
                                    "tor_ready": false, "subscribed": false])
            XCTAssertNotNil(pending.status)
            XCTAssertThrowsError(try pending.command(.start))
            XCTAssertEqual(try pending.command(.abort), ["op": "abort_switch", "expected": token])
        }
        for state in ["waiting_test", "cleanup"] {
            XCTAssertThrowsError(try view(["switch_state": state, "switch_token": token, "can_abort": true]))
            let committed = try view(["switch_state": state])
            XCTAssertThrowsError(try committed.command(.abort))
            XCTAssertThrowsError(try committed.command(.start))
        }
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
