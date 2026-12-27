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

    func testACallNobodyPickedUpIsUnansweredForTheCallerToo() {
        var ledger = CallLedger()
        let native = UUID()
        _ = ledger.outgoing(key("a"), name: nil, native: native)
        XCTAssertEqual(ledger.ended(key("a")), .ended(native, .unanswered))

        let second = UUID()
        _ = ledger.outgoing(key("b"), name: nil, native: second)
        XCTAssertEqual(ledger.connected(key("b")), .connected(second))
        XCTAssertNil(ledger.connected(key("b")), "reported once")
        XCTAssertEqual(ledger.ended(key("b")), .ended(second, .remote))
    }

    func testOnlyAnUnansweredIncomingCallRings() {
        var ledger = CallLedger()
        XCTAssertFalse(ledger.ringing)
        let key = CallLedger.Key(chat: UUID(), id: "r")
        let native = UUID()
        _ = ledger.incoming(key, name: nil, native: native)
        XCTAssertTrue(ledger.ringing)
        XCTAssertEqual(ledger.answer(native), key)
        XCTAssertFalse(ledger.ringing, "answered")
        _ = ledger.ended(key)
        XCTAssertFalse(ledger.ringing, "over")

        var caller = CallLedger()
        _ = caller.outgoing(CallLedger.Key(chat: UUID(), id: "o"), name: nil)
        XCTAssertFalse(caller.ringing, "an outgoing call never rings here")
    }

    func testTheSystemIsAskedToAnswerOnlyWhileTheCallRings() {
        var ledger = CallLedger()
        let key = CallLedger.Key(chat: UUID(), id: "s")
        let native = UUID()
        _ = ledger.incoming(key, name: nil, native: native)
        XCTAssertNil(ledger.answerable(CallLedger.Key(chat: key.chat, id: "other")))
        XCTAssertEqual(ledger.answerable(key), native)
        // Answered on the system screen first: the app's own answer must
        // not send the system a second one.
        _ = ledger.answer(native)
        XCTAssertNil(ledger.answerable(key))
    }

    func testTheSystemHoldsOnlyACallItShowsAsConnected() {
        var ledger = CallLedger()
        let key = CallLedger.Key(chat: UUID(), id: "h")
        let native = UUID()
        _ = ledger.incoming(key, name: nil, native: native)
        XCTAssertFalse(ledger.holds(key), "ringing")
        // Answered inside the app while the system refused its own
        // answer: media flows, the system still shows a ringing call.
        XCTAssertNil(ledger.connected(key))
        XCTAssertFalse(ledger.holds(key), "connected in the app, never answered for the system")
        _ = ledger.answer(native)
        XCTAssertFalse(ledger.holds(key), "answered, no media yet")
        _ = ledger.connected(key)
        XCTAssertTrue(ledger.holds(key))
        XCTAssertFalse(ledger.holds(CallLedger.Key(chat: key.chat, id: "other")))
        _ = ledger.hangUp(native)
        XCTAssertFalse(ledger.holds(key), "the system let go of it")
    }
}
