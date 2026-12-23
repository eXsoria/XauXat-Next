import XCTest
@testable import XauXatNext

final class XauCallOptionsTests: XCTestCase {
    func testLegacyTURNLinesKeepCredentialsOutOfEndpoints() throws {
        let tcp = "turns:sample%40me:test%3Apass@relay.example.test:443?transport=tcp"
        let udp = "turn://sample:test@relay.example.test:3478?transport=udp"
        let servers = try XauCallServerList.parse(["\(tcp)\r\n\(udp)\n"])
        XCTAssertEqual(servers.flatMap(\.urls), ["turns:relay.example.test:443?transport=tcp",
                                                 "turn:relay.example.test:3478?transport=udp"])
        XCTAssertEqual(servers[0].username, "sample@me")
        XCTAssertEqual(servers[0].credential, "test:pass")
        for invalid in [[""], [tcp, tcp], ["stun:relay.example.test:443"],
                        ["turn:user:test@relay.example.test:0"], ["turn:user:test@127.0.0.1:3478"],
                        ["turns:user:%00@relay.example.test:443"], ["turns:relay.example.test:443"]] {
            XCTAssertThrowsError(try XauCallServerList.parse(invalid))
        }
    }
}
