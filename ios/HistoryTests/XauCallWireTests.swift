import CryptoKit
import XCTest
@testable import XauXatNext

final class XauCallWireTests: XCTestCase {
    func test379AudioFramesAndKeyAgreement() throws {
        let a = XauCallKey(), b = XauCallKey()
        XCTAssertNotEqual(a.advertised, b.advertised)
        XCTAssertNoThrow(try a.agree("MCowBQYDK2VuAyEAE75P6uryBMf9M1j8nAByGIHRdCeBKCJ-xnTzf3_pe20="))
        XCTAssertThrowsError(try a.agree("bad"))
        let caller = try XauCallFrames(a.agree(b.advertised))
        let callee = try XauCallFrames(b.agree(a.advertised))
        let reference = XauCallFrames(SymmetricKey(data: Data(0..<32)))
        defer { caller.close(); callee.close(); reference.close() }
        // Independent AESGCM fixture, key 00..1f, IV 00..0b, 379 wire order.
        let fixture = try XCTUnwrap(Data(base64Encoded: "+EYA1SIKmpa7xGurWEt1/HM4SVoAAQIDBAUGBwgJCgs="))
        let opus = Data([0xf8, 1, 2, 3])
        XCTAssertEqual(try reference.open(fixture), opus)
        var sent = try caller.seal(opus)
        XCTAssertEqual(sent.count, opus.count + 28)
        XCTAssertEqual(sent.first, opus.first)
        XCTAssertEqual(try callee.open(sent), opus)
        XCTAssertEqual(try caller.open(callee.seal(opus)), opus)
        sent[1] ^= 1
        XCTAssertThrowsError(try callee.open(sent))
        XCTAssertThrowsError(try callee.open(Data(repeating: 0, count: 28)))
    }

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
        a=inactive
        m=audio 9 UDP/TLS/RTP/SAVPF 111
        a=mid:2
        a=inactive
        m=video 9 UDP/TLS/RTP/SAVPF 96
        a=mid:3
        a=inactive
        """
        let offer = try XauCallSession(
            rtcSession: XauCallWire.pack(XauCallWire.Description(type: .offer, sdp: sdp)),
            rtcIceCandidates: XauCallWire.pack([host, relay])
        )
        let (clean, candidates) = try XauCallWire.unpack(offer, kind: .offer)
        XCTAssertTrue(clean.contains("m=audio 9 UDP/TLS/RTP/SAVPF"))
        XCTAssertEqual(clean.components(separatedBy: "a=inactive").count, 4)
        XCTAssertFalse(clean.contains("m=audio 0 "))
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
