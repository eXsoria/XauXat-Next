import XCTest
@testable import XauXatNext

final class ConversationClearTests: XCTestCase {
    private let owner = UUID()
    private let identity = DirectIdentity(environment: UUID(), profile: UUID(), conversation: UUID())
    private let session = UUID()
    private let view = NSObject()
    private let token = Data(repeating: 1, count: 32).base64EncodedString()

    private func snapshot(_ token: String?, blocked: Bool = false, empty: Bool = false) throws -> PairedSnapshot {
        let row: [String: Any] = ["id": Data(repeating: 3, count: 16).base64EncodedString(),
                                  "state": 0, "text": "uma mensagem"]
        var wire: [String: Any] = ["phase": blocked ? "blocked" : "active", "link": "",
                                   "name": "Pessoa", "rows": empty ? [] : [row], "confirmation_pending": false]
        if blocked { wire["revocation_pending"] = true }
        if let token { wire["clear_token"] = token }
        return try PairedSnapshot(data: JSONSerialization.data(withJSONObject: wire))
    }

    private func select(_ snapshot: PairedSnapshot, session: UUID? = nil, owner: UUID? = nil,
                        view: NSObject? = nil, protection: ConversationProtection = .init()) -> ConversationClear? {
        ConversationClear(scope: .init(owner: owner ?? self.owner, identity: identity),
                          session: session ?? self.session, bookmark: ObjectIdentifier(view ?? self.view),
                          protection: protection, snapshot: snapshot)
    }

    func testOlderSnapshotsAndInFlightOperationsCannotBeCleared() throws {
        XCTAssertNil(select(try snapshot(nil)))
        XCTAssertNil(select(try snapshot(nil, empty: true)))
        XCTAssertThrowsError(try snapshot(token, empty: true))
        for invalid in ["", String(token.dropLast()), Data(count: 33).base64EncodedString(),
                        String(token.dropLast(2)) + "!="] {
            XCTAssertThrowsError(try snapshot(invalid))
        }
    }

    func testConsentBoundToOwnerSessionAndSnapshotWithoutSendingThePINOrBody() throws {
        for blocked in [false, true] {
            let current = try snapshot(token, blocked: blocked)
            let request = try XCTUnwrap(select(current))
            XCTAssertEqual(request.command(matching: select(current)), ["op": "clear_history", "expected": token])
            XCTAssertNil(request.command(matching: nil))
            XCTAssertNil(request.command(matching: select(current, owner: UUID())))
            XCTAssertNil(request.command(matching: select(current, session: UUID())))
            XCTAssertNil(request.command(matching: select(current, view: NSObject())))
            XCTAssertNil(request.command(matching: select(try snapshot(token, blocked: !blocked))))
            let replacement = Data(repeating: 2, count: 32).base64EncodedString()
            XCTAssertNil(request.command(matching: select(try snapshot(replacement, blocked: blocked))))
        }
    }

    func testProtectedListHasNoSelectionAndOpeningANewRouteInvalidatesOldConsent() throws {
        let full = try snapshot(token)
        var protection = ConversationProtection(stamp: .init(id: UUID(), method: .separatePIN))
        XCTAssertNil(protection.receive(full).clearToken)
        XCTAssertNil(select(full, protection: protection))
        protection.open(UUID(), snapshot: full)
        let request = try XCTUnwrap(select(full, protection: protection))
        XCTAssertNil(protection.receive(full).clearToken)
        XCTAssertNotNil(request.command(matching: select(full, protection: protection)))
        protection.close()
        XCTAssertNil(request.command(matching: select(full, protection: protection)))
        protection.open(UUID(), snapshot: full)
        XCTAssertNil(request.command(matching: select(full, protection: protection)))
        XCTAssertNil(request.command(matching: select(full)))
    }
}
