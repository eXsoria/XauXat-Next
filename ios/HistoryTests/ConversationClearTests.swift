import XCTest
@testable import XauXatNext

final class ConversationClearTests: XCTestCase {
    private let owner = UUID()
    private let identity = DirectIdentity(environment: UUID(), profile: UUID(), conversation: UUID())
    private let session = UUID()
    private let view = NSObject()
    private let token = Data(repeating: 1, count: 32).base64EncodedString()

    private func snapshot(_ token: String?, blocked: Bool = false, empty: Bool = false,
                          delete: String? = nil, hidden: Bool = false, contact: String? = nil) throws -> PairedSnapshot {
        let row: [String: Any] = ["id": Data(repeating: 3, count: 16).base64EncodedString(),
                                  "state": 0, "text": "uma mensagem"]
        var wire: [String: Any] = ["phase": blocked ? "blocked" : "active", "link": "",
                                   "name": "Pessoa", "rows": empty ? [] : [row], "confirmation_pending": false]
        if blocked { wire["revocation_pending"] = true }
        if let token { wire["clear_token"] = token }
        if let delete { wire["delete_token"] = delete }
        if let contact { wire["contact_token"] = contact }
        if hidden { wire["chat_deleted"] = true }
        return try PairedSnapshot(data: JSONSerialization.data(withJSONObject: wire))
    }

    private func select(_ snapshot: PairedSnapshot, session: UUID? = nil, owner: UUID? = nil,
                        view: NSObject? = nil, protection: ConversationProtection = .init(),
                        purpose: ConversationClear.Purpose = .history) -> ConversationClear? {
        ConversationClear(scope: .init(owner: owner ?? self.owner, identity: identity),
                          session: session ?? self.session, bookmark: ObjectIdentifier(view ?? self.view),
                          protection: protection, snapshot: snapshot, purpose: purpose)
    }

    func testListDeletionIsDifferentFromClearingLocalMessages() throws {
        let removal = Data(repeating: 3, count: 32).base64EncodedString()
        let current = try snapshot(token, delete: removal)
        let chat = try XCTUnwrap(select(current, purpose: .chat))
        let history = try XCTUnwrap(select(current))
        XCTAssertEqual(chat.command(matching: select(current, purpose: .chat)),
                       ["op": "delete_chat", "expected": removal])
        XCTAssertNil(history.command(matching: chat))
        XCTAssertNil(chat.command(matching: history))
        XCTAssertNil(current.withoutMessages().deleteToken)
        var protection = ConversationProtection(stamp: .init(id: UUID(), method: .appPIN))
        protection.open(UUID(), snapshot: current)
        XCTAssertNil(select(current, protection: protection, purpose: .chat))
        XCTAssertNil(select(try snapshot(nil, blocked: true), purpose: .chat))
        XCTAssertThrowsError(try snapshot(token, delete: token))
        XCTAssertThrowsError(try snapshot(nil, blocked: true, delete: removal))
        XCTAssertThrowsError(try snapshot(nil, delete: "incompleto"))
    }

    func testOnlyAnExplicitlyDeletedEmptyConversationLeavesTheChatList() throws {
        let empty = try snapshot(nil, empty: true, delete: token)
        XCTAssertTrue(empty.listedInChats(locked: false))
        XCTAssertNotNil(select(empty, purpose: .chat))
        XCTAssertNil(select(empty))
        XCTAssertTrue(try snapshot(nil, empty: true).listedInChats(locked: false))
        let removed = try snapshot(nil, empty: true, hidden: true)
        XCTAssertFalse(removed.listedInChats(locked: false))
        XCTAssertTrue(removed.listedInChats(locked: true))
        XCTAssertEqual(removed.phase, .active)
        XCTAssertNil(select(removed, purpose: .chat))
        XCTAssertThrowsError(try snapshot(nil, empty: true, delete: token, hidden: true))
        XCTAssertThrowsError(try snapshot(nil, hidden: true))
        XCTAssertThrowsError(try snapshot(nil, blocked: true, empty: true, hidden: true))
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

    func testDeletingAContactIsBoundToOneSessionAndWorksAfterChatRemovalOrBlock() throws {
        let contact = Data(repeating: 6, count: 32).base64EncodedString()
        let removal = Data(repeating: 4, count: 32).base64EncodedString()
        let full = try snapshot(token, delete: removal, contact: contact)
        let blocked = try snapshot(token, blocked: true, contact: contact)
        let hidden = try snapshot(nil, empty: true, hidden: true, contact: contact)
        for value in [full, blocked, hidden] {
            let request = try XCTUnwrap(select(value, purpose: .contact))
            XCTAssertEqual(request.command(matching: select(value, purpose: .contact)),
                           ["op": "delete_contact", "expected": contact])
            XCTAssertNil(request.command(matching: select(value, session: UUID(), purpose: .contact)))
            XCTAssertNil(request.command(matching: select(value, owner: UUID(), purpose: .contact)))
            XCTAssertNil(request.command(matching: select(value, purpose: .history)))
            XCTAssertNil(request.command(matching: select(value, purpose: .chat)))
            XCTAssertNil(value.withoutMessages().contactToken)
        }
        XCTAssertThrowsError(try snapshot(token, contact: token))
        XCTAssertThrowsError(try snapshot(nil, delete: token, contact: token))
        XCTAssertThrowsError(try snapshot(nil, contact: "incompleto"))
        var state = ConversationProtection(stamp: .init(id: UUID(), method: .separatePIN))
        XCTAssertNil(select(full, protection: state, purpose: .contact))
        state.open(UUID(), snapshot: full)
        let choice = try XCTUnwrap(select(full, protection: state, purpose: .contact))
        state.close()
        XCTAssertNil(choice.command(matching: select(full, protection: state, purpose: .contact)))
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
