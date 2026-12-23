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
        let nonce = Data(repeating: 3, count: 24).base64EncodedString()
        let maximum = Data(repeating: 255, count: 3088).base64EncodedString().replacingOccurrences(of: "/", with: "_")
        func payload(_ n: String, _ v: String) -> XauPushChallenge? {
            XauPushChallenge(["notificationData": ["nonce": n, "verification": v]])
        }
        XCTAssertEqual(maximum.utf8.count, 4120)
        XCTAssertNil(payload(nonce, maximum + "A"))
        XCTAssertNil(payload(nonce + "A", maximum))
        XCTAssertNil(payload(String(nonce.dropLast()), maximum))
        XCTAssertNotNil(payload(nonce, Data(repeating: 1, count: 50).base64EncodedString()))
        let challenge = try XCTUnwrap(payload(nonce, maximum))
        let request = XauPushCommand(op: "ntf_verify", device: XauPushCommand.hex(Data([0, 15, 255])),
                                    nonce: challenge.nonce, verification: challenge.verification)
        let wire = try JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: String]
        XCTAssertEqual(wire, ["op": "ntf_verify", "device": "000fff", "nonce": nonce, "verification": maximum])
    }
}
