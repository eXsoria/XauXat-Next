import Foundation
import XCTest
@testable import XauXatNext

final class PushProtocolTests: XCTestCase {
    func testOnionOnlyAndExactAPNsPayload() throws {
        let pin = Data(repeating: 1, count: 32).base64EncodedString()
        let onion = String(repeating: "a", count: 56) + ".onion"
        func address(_ hosts: String) -> String {
            Data("ntf://\(pin)@\(hosts):443".utf8).base64EncodedString()
        }
        let config = try XCTUnwrap(XauPushConfiguration(address("example.invalid,\(onion)"), provider: "development"))
        XCTAssertEqual(config.server.onion, onion)
        XCTAssertEqual(config.server.pin, pin)
        XCTAssertNil(XauPushConfiguration(address("example.invalid"), provider: "production"))
        XCTAssertNil(XauPushConfiguration(address(onion), provider: "invalid"))
        XCTAssertNil(XauPushChallenge(["verification": "v", "nonce": "n"]))
        let challenge = try XCTUnwrap(XauPushChallenge(["notificationData": ["nonce": "n+/", "verification": "v=="]]))
        let request = XauPushCommand(op: "ntf_verify", device: XauPushCommand.hex(Data([0, 15, 255])),
                                    nonce: challenge.nonce, verification: challenge.verification)
        let wire = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: String]
        XCTAssertEqual(wire, ["op": "ntf_verify", "device": "000fff", "nonce": "n+/", "verification": "v=="])
    }
}
