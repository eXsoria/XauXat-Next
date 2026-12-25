import XCTest
@testable import XauXatNext

final class CallLedgerTests: XCTestCase {
    private let chat = UUID()
    private func key(_ id: String) -> CallLedger.Key { .init(chat: chat, id: id) }

    func testRepeatedAndLateInvitationsRingOnce() {
        var ledger = CallLedger()
        let native = UUID()
        XCTAssertEqual(ledger.incoming(key("a"), name: "Ana", native: native), .incoming(native, name: "Ana"))
        XCTAssertNil(ledger.incoming(key("a"), name: "Ana"))
        // A second caller does not replace the call on screen.
        XCTAssertNil(ledger.incoming(key("b"), name: "Rui"))
        XCTAssertEqual(ledger.ended(key("a")), .ended(native, .unanswered))
        // The same invitation delivered again after it ended stays silent.
        XCTAssertNil(ledger.incoming(key("a"), name: "Ana"))
        XCTAssertNil(ledger.ended(key("a")))
    }

    func testCancelBeforeAnswerIsMissedAndAnswerAfterwardsFails() {
        var ledger = CallLedger()
        let native = UUID()
        _ = ledger.incoming(key("a"), name: nil, native: native)
        XCTAssertEqual(ledger.ended(key("a")), .ended(native, .unanswered))
        XCTAssertNil(ledger.answer(native))
        XCTAssertNil(ledger.hangUp(native))
        XCTAssertNil(ledger.current)
    }

    func testAnsweredCallConnectsOnceAndEndsAsRemote() {
        var ledger = CallLedger()
        let native = UUID()
        _ = ledger.incoming(key("a"), name: "Ana", native: native)
        XCTAssertNil(ledger.connected(key("a")), "not answered yet")
        XCTAssertEqual(ledger.answer(native), key("a"))
        XCTAssertNil(ledger.answer(native), "answered twice")
        XCTAssertEqual(ledger.connected(key("a")), .connected(native))
        XCTAssertNil(ledger.connected(key("a")))
        XCTAssertEqual(ledger.ended(key("a")), .ended(native, .remote))
    }

    func testEndReasonsAndLocalHangUp() {
        var ledger = CallLedger()
        let first = UUID(), second = UUID(), third = UUID()
        _ = ledger.incoming(key("a"), name: "Ana", native: first)
        XCTAssertEqual(ledger.ended(key("a"), elsewhere: true), .ended(first, .answeredElsewhere))
        XCTAssertEqual(ledger.outgoing(key("b"), name: "Ana", native: second), .outgoing(second, name: "Ana"))
        XCTAssertEqual(ledger.ended(key("b"), failed: true), .ended(second, .failed))
        _ = ledger.outgoing(key("c"), name: "Ana", native: third)
        XCTAssertEqual(ledger.hangUp(third), key("c"))
        // The engine confirming the end later reports nothing more.
        XCTAssertNil(ledger.ended(key("c")))
    }

    func testEndSeenBeforeTheInvitationSuppressesIt() {
        var ledger = CallLedger()
        XCTAssertNil(ledger.ended(key("a")))
        XCTAssertNil(ledger.incoming(key("a"), name: "Ana"))
        XCTAssertNotNil(ledger.incoming(key("b"), name: "Ana"))
    }

    func testProtectedConversationsNeverGiveTheirName() {
        var ledger = CallLedger()
        let native = UUID()
        XCTAssertEqual(ledger.incoming(key("a"), name: nil, native: native), .incoming(native, name: "XauXat"))
        XCTAssertEqual(CallLedger.name(""), "XauXat")
    }

    func testResetRefusalAndLockLeaveNoCallBehind() {
        var ledger = CallLedger()
        let native = UUID()
        _ = ledger.incoming(key("a"), name: "Ana", native: native)
        XCTAssertEqual(ledger.reset(), key("a"))
        XCTAssertNil(ledger.reset())
        _ = ledger.incoming(key("b"), name: "Ana", native: native)
        XCTAssertEqual(ledger.refused(native), key("b"))
        _ = ledger.incoming(key("c"), name: "Ana", native: native)
        XCTAssertEqual(ledger.lock(), native)
        XCTAssertNil(ledger.current)
        // After a lock the memory of closed calls is gone with the account.
        XCTAssertNotNil(ledger.incoming(key("a"), name: "Ana"))
    }

    func testOnlyTheLatestClosedCallsAreRemembered() {
        var ledger = CallLedger()
        for index in 0..<40 { _ = ledger.ended(key("\(index)")) }
        XCTAssertNotNil(ledger.incoming(key("0"), name: nil), "oldest forgotten")
        _ = ledger.reset()
        XCTAssertNil(ledger.incoming(key("39"), name: nil))
    }

    func testAPushRingsBeforeTheEngineAndTheInvitationAdoptsIt() {
        var ledger = CallLedger()
        let native = UUID()
        XCTAssertEqual(ledger.woke(id: "a", native: native), .ring(native))
        XCTAssertTrue(ledger.awaitingEngine)
        // The same call seen by the engine does not ring a second time.
        XCTAssertEqual(ledger.incoming(key("a"), name: "Ana"), .adopted(native))
        XCTAssertFalse(ledger.awaitingEngine)
        XCTAssertEqual(ledger.current, key("a"))
        XCTAssertNil(ledger.unclaimed(native), "claimed calls are not timed out")
        XCTAssertEqual(ledger.answer(native), key("a"))
    }

    func testEveryPushGetsACallAndUselessOnesAreDiscarded() {
        var ledger = CallLedger()
        let first = UUID(), other = UUID()
        XCTAssertEqual(ledger.woke(id: nil, native: other), .discard(other), "unreadable push")
        XCTAssertEqual(ledger.woke(id: "a", native: first), .ring(first))
        XCTAssertEqual(ledger.woke(id: "a", native: other), .discard(other), "repeated push")
        XCTAssertEqual(ledger.woke(id: "b", native: other), .discard(other), "line busy")
        // A different invitation does not take over the call on screen.
        XCTAssertNil(ledger.incoming(key("b"), name: nil))
        XCTAssertEqual(ledger.unclaimed(first), .ended(first, .unanswered))
        XCTAssertEqual(ledger.woke(id: "a", native: other), .discard(other), "push for a call already over")
    }

    func testCallWakeCarriesOnlyAnId() {
        XCTAssertEqual(CallWake(["xauCall": ["id": "Zm9v-_8="]])?.id, "Zm9v-_8=")
        XCTAssertEqual(CallWake(CallWake(id: "abc").payload), CallWake(id: "abc"))
        for bad: [AnyHashable: Any] in [[:], ["xauCall": "a"], ["xauCall": ["id": ""]], ["xauCall": ["id": "a b"]],
                                        ["xauCall": ["id": String(repeating: "a", count: 65)]],
                                        ["xauCall": ["id": "a", "name": "Ana"]], ["other": ["id": "a"]]] {
            XCTAssertNil(CallWake(bad))
        }
    }
}
