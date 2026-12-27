import XCTest
@testable import XauXatNext

final class CallSignalTests: XCTestCase {
    func testOfferAnswerExtraAndExpiryRequireTheOriginalCall() throws {
        let id = Data(repeating: 3, count: 16).base64EncodedString()
        let other = Data(repeating: 5, count: 16).base64EncodedString()
        func signal(_ phase: String, _ outgoing: Bool) throws -> CallSignal {
            let json = """
            {"id":"\(id)","outgoing":\(outgoing),"phase":"\(phase)","extras":0,"expires_at":1000}
            """
            return try JSONDecoder().decode(CallSignal.self, from: Data(json.utf8))
        }
        let invited = try signal("incoming", false)
        let offer = try signal("offer_received", true)
        let answer = try signal("answered", false)
        let now = Date(timeIntervalSince1970: 990)
        let key = XauCallKey().advertised
        let invite = try CallSignal.Action.invite(key).command(id: nil, current: nil)
        XCTAssertEqual(invite["call_dh_pub_key"], key)
        let encrypted = try CallSignal.Action.offer("s", "c", key).command(id: id, current: invited, now: now)
        XCTAssertEqual(encrypted["call_dh_pub_key"], key)
        let data = try JSONSerialization.data(withJSONObject: ["extra": [], "call_dh_pub_key": key] as [String: Any])
        XCTAssertEqual(try JSONDecoder().decode(CallSignal.Remote.self, from: data).publicKey, key)
        let propose = CallSignal.Action.offer("s", "c", nil)
        XCTAssertEqual(try propose.command(id: id, current: invited, now: now),
                       ["op":"call_offer", "id":id, "rtc_session":"s", "rtc_ice_candidates":"c"])
        XCTAssertThrowsError(try propose.command(id: id, current: offer, now: now))
        XCTAssertThrowsError(try signal("incoming", true))
        XCTAssertThrowsError(try CallSignal.Action.invite("public").command(id: nil, current: invited))
        let accept = CallSignal.Action.answer("s", "c")
        XCTAssertEqual(try accept.command(id: id, current: offer, now: now)["op"], "call_answer")
        let extra = CallSignal.Action.extra("more")
        XCTAssertEqual(try extra.command(id: id, current: answer, now: now)["rtc_ice_candidates"], "more")
        XCTAssertThrowsError(try extra.command(id: other, current: answer, now: now))
        XCTAssertThrowsError(try extra.command(id: id, current: answer, now: answer.expiresAt))
        XCTAssertThrowsError(try CallSignal.Action.end.command(id: id, current: nil))
        let payload = CallSignal.Remote(session: nil, candidates: nil, extra: ["one", "two"])
        XCTAssertEqual(try Array(payload.additions(after: 1)), ["two"])
        XCTAssertThrowsError(try payload.additions(after: 3))
    }
}
