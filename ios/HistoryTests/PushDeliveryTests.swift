import Foundation
import XCTest
@testable import XauXatNext

final class PushDeliveryTests: XCTestCase {
    func testNoticesKeepOnlyCiphertextAndMatchOnlyCandidateContacts() throws {
        let nonce = Data(repeating: 3, count: 24).base64EncodedString()
        func event(_ fields: [String: Any]) -> XauPushEvent? {
            XauPushEvent(["notificationData": fields, "aps": ["alert": "unused"]])
        }
        func notice(_ value: UInt8) throws -> XauPushEnvelope {
            let message = Data(repeating: value, count: 3088).base64EncodedString().replacingOccurrences(of: "/", with: "_")
            guard case .notice(let item) = event(["nonce": nonce, "message": message]) else {
                throw NSError(domain: "test", code: 1)
            }
            return item
        }
        guard case .checkMessages = event(["checkMessages": true]) else { return XCTFail("Missing periodic check") }
        XCTAssertNil(event(["checkMessages": 1]))
        XCTAssertNil(event(["checkMessages": false]))
        XCTAssertNil(event(["checkMessages": true, "nonce": nonce, "message": "a"]))
        XCTAssertNil(event(["nonce": nonce, "message": "not a ciphertext"]))
        let first = try notice(255)
        XCTAssertNil(event(["nonce": nonce, "message": first.message + "A"]))
        var inbox = XauPushInbox()
        inbox.append(first)
        inbox.append(first)
        XCTAssertEqual(inbox.envelopes, [first])
        for value in 0..<XauPushInbox.capacity { inbox.append(try notice(UInt8(value))) }
        inbox.consume(first)
        XCTAssertEqual(inbox.envelopes.count, XauPushInbox.capacity)
        XCTAssertEqual(inbox.envelopes.first, try notice(0))

        let request = try XCTUnwrap(XauNoticeRequest(first, contacts: [18, 30]))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(request)) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["op", "nonce", "message", "contacts"])
        XCTAssertEqual(object["op"] as? String, "ntf_notice")
        XCTAssertEqual(request.matches(in: Data(#"{"contacts":[30]}"#.utf8)), [30])
        XCTAssertEqual(request.matches(in: Data(#"{"contacts":[]}"#.utf8)), [])
        XCTAssertNil(request.matches(in: Data(#"{"contacts":[31]}"#.utf8)))
        XCTAssertNil(request.matches(in: Data(#"{"contacts":[18,18]}"#.utf8)))
        XCTAssertNil(XauNoticeRequest(first, contacts: []))
        XCTAssertNil(XauNoticeRequest(first, contacts: [18, 18]))
    }
}
