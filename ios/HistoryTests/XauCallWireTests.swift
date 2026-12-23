import XCTest
@testable import XauXatNext

final class XauCallWireTests: XCTestCase {
    func testRelayOnlySessionAndIncomingLegacyOffer() throws {
        let valid = XauCallRelay(urls: ["turns:relay.example.test:443?transport=tcp"],
                                 username: "test", credential: "test")
        XCTAssertTrue(XauCallRelay.validated([valid]))
        for bad in ["stun:relay.example.test:443", "turn:me@relay.example.test:443", "turn:127.0.0.1:123"] {
            XCTAssertFalse(XauCallRelay.validated([.init(urls: [bad], username: "test", credential: "test")]))
        }
        let host = XauCallCandidate(sdpMid: "0", sdpMLineIndex: 0,
                                    candidate: "candidate:1 1 udp 100 10.1.1.1 5000 typ host")
        let relay = XauCallCandidate(sdpMid: "0", sdpMLineIndex: 0,
                                     candidate: "candidate:2 1 udp 101 203.0.113.8 52000 typ relay raddr 10.1.1.1 rport 5000")
        let sdp = """
        v=0
        o=- 123 2 IN IP4 10.1.1.1
        s=-
        t=0 0
        m=audio 5000 UDP/TLS/RTP/SAVPF 111
        c=IN IP4 10.1.1.1
        a=rtcp:5001 IN IP4 10.1.1.1
        a=fingerprint:sha-256 00:11
        a=mid:0
        a=rtcp-mux
        a=\(host.candidate)
        m=video 9 UDP/TLS/RTP/SAVPF 96
        a=mid:1
        """
        let offer = try XauCallSession(
            rtcSession: XauCallWire.pack(XauCallWire.Description(type: .offer, sdp: sdp)),
            rtcIceCandidates: XauCallWire.pack([host, relay])
        )
        let (clean, candidates) = try XauCallWire.unpack(offer, kind: .offer)
        XCTAssertTrue(clean.contains("m=audio 9 UDP/TLS/RTP/SAVPF"))
        XCTAssertFalse(clean.contains("10.1.1.1"))
        XCTAssertFalse(clean.contains("candidate:"))
        XCTAssertEqual(candidates.map(\.candidate), ["candidate:2 1 udp 101 203.0.113.8 52000 typ relay"])
        XCTAssertThrowsError(try XauCallWire.unpack(offer, kind: .answer))
        let answer = try XauCallWire.session(sdp, kind: .answer, candidates: [relay, host])
        XCTAssertEqual(try XauCallWire.unpack(answer, kind: .answer).0, clean)
        XCTAssertEqual(try XauCallWire.candidates(answer.rtcIceCandidates), candidates)
        XCTAssertTrue(try XauCallWire.candidates("NoXSA===").isEmpty) // LZString.compressToBase64("[]")
        for malformed in ["", "AAAA", "AA_=", "N==A", String(repeating: "A", count: 4100)] {
            XCTAssertThrowsError(try XauCallWire.candidates(malformed))
        }
    }
}
