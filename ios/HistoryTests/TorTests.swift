import XCTest
@testable import XauXatNext

final class TorTests: XCTestCase {
    // Calls the real framework without starting Tor or touching the network.
    func testRealDynamicProviderMatchesPinnedEngine() {
        XCTAssertEqual(TorControl.provider, "tor 0.4.9.17")
    }

    private func answer(_ status: String, _ listener: String) -> [UInt8] {
        Array(("250-status/circuit-established=\(status)\r\n" +
               "250-net/listeners/socks=\(listener)\r\n250 OK\r\n").utf8)
    }

    func testOnlyEstablishedPrivateListener() throws {
        let local = "\"127.0.0.1:48923\""
        XCTAssertNil(try TorControlReply.port(answer("0", local)))
        XCTAssertEqual(try TorControlReply.port(answer("1", local)), 48923)
        XCTAssertThrowsError(try TorControlReply.port(answer("10", local)))
        XCTAssertThrowsError(try TorControlReply.port(Array(answer("1", local).dropLast())))
        for invalid in ["", "\"0.0.0.0:9000\"", "127.0.0.1:8080", "\"localhost:8080\"",
                        "\"127.0.0.1:00042\"", "\"127.0.0.1:65536\"", "\"127.0.0.1:1\"",
                        "\(local) \(local)", "\(local)\r\n650 NOTICE test"] {
            XCTAssertThrowsError(try TorControlReply.port(answer("1", invalid)))
        }
    }

    func testRevalidationAndRevocation() {
        var gate = TorPermission()
        let wifi = TorPath(kind: .wifi, ipv4: true, ipv6: true)
        gate.reset(wifi)
        let first = gate.token
        XCTAssertTrue(gate.complete(first, port: 4000))
        XCTAssertFalse(gate.complete(first, port: 4000))
        XCTAssertTrue(gate.complete(first, port: nil))
        XCTAssertNil(gate.route)
        XCTAssertTrue(gate.complete(first, port: 4100))
        gate.reset(wifi)
        XCTAssertNil(gate.route)
        XCTAssertFalse(gate.complete(first, port: 4000))
        let second = gate.token
        XCTAssertTrue(gate.complete(second, port: 4200))
        XCTAssertEqual(gate.route, TorRoute(path: .wifi, port: 4200))
        gate.reset(nil)
        XCTAssertNil(gate.route)
        XCTAssertFalse(gate.complete(second, port: 4200))
        XCTAssertFalse(gate.complete(gate.token, port: 4300))
    }
}
