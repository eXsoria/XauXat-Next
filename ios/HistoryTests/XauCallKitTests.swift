import CallKit
import XCTest
@testable import XauXatNext

/// Talks to the real CallKit of the runtime the tests are hosted on, through
/// the app's own provider: a second provider in the process makes the system
/// end the calls of the first.
@MainActor
final class XauCallKitTests: XCTestCase {
    private let observer = CXCallObserver()
    private struct Ended: Equatable {
        let key: CallLedger.Key
        let origin: XauCallKit.Origin
    }
    // Every end the adapter told the engine about, and who caused it.
    private var origins: [Ended] = []

    private func fresh() -> XauCallKit {
        let calls = XauCallKit.shared
        calls.lock()
        calls.handlers = .init()
        origins = []
        calls.observe = { [weak self] in self?.origins.append(Ended(key: $0, origin: $1)) }
        return calls
    }

    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<40 where !condition() { try? await Task.sleep(nanoseconds: 50_000_000) }
        return condition()
    }

    /// Rings a call, or skips where the runtime cannot (no VoIP background
    /// mode, or a call service that drops ringing calls by itself).
    private func ring(_ calls: XauCallKit, _ key: CallLedger.Key) async throws -> UUID {
        let shown = await calls.incoming(key, name: nil)
        if !shown {
            // The provider may reset during the asynchronous report. It must
            // forget the native call and notify exactly once for this key.
            XCTAssertNil(calls.ledger.current)
            XCTAssertNil(calls.ledger.native)
            var asked = calls.ledger
            XCTAssertNil(asked.incoming(key, name: nil), "the adapter never asked the system")
            try XCTSkipIf(origins == [Ended(key: key, origin: .system)],
                          "The system ended the call before completing its report")
            try XCTSkipIf(origins == [Ended(key: key, origin: .reset)],
                          "CallKit reset the provider before completing its report")
            XCTAssertEqual(origins, [], "a refused call has no end to tell")
            throw XCTSkip("This runtime refused the incoming call")
        }
        return try XCTUnwrap(calls.ledger.native)
    }

    /// Answers as the system screen does, or skips where the call service
    /// ended the ringing call first. Any other refusal is a failure.
    private func answerOnTheSystemScreen(_ native: UUID, _ key: CallLedger.Key) async throws {
        if await request(CXAnswerCallAction(call: native)) { return }
        _ = await eventually { !self.origins.isEmpty }
        try XCTSkipIf(origins == [Ended(key: key, origin: .system)],
                      "This runtime had already dropped the ringing call")
        XCTFail("the system refused to answer a call it still had: \(origins)")
    }

    private func request(_ action: CXCallAction) async -> Bool {
        await withCheckedContinuation { continuation in
            CXCallController().request(CXTransaction(action: action)) { continuation.resume(returning: $0 == nil) }
        }
    }

    func testAVerdictInTimeIsTheSystemsOwn() async {
        let dropped = Dropped()
        let accepted = await XauCallKit.settled(UUID(), patience: 5, drop: dropped.add) { $0(nil) }
        XCTAssertTrue(accepted)
        let refused = await XauCallKit.settled(UUID(), patience: 5, drop: dropped.add) { $0(CocoaError(.userCancelled)) }
        XCTAssertFalse(refused)
        XCTAssertEqual(dropped.calls, [])
    }

    func testACallAcceptedAfterGivingUpIsEndedAtOnce() async {
        let dropped = Dropped()
        let native = UUID()
        var answer: (@Sendable (Error?) -> Void)?
        let shown = await XauCallKit.settled(native, patience: 0.05, drop: dropped.add) { answer = $0 }
        XCTAssertFalse(shown, "nobody waits for ever")
        XCTAssertEqual(dropped.calls, [])
        answer?(nil)
        XCTAssertEqual(dropped.calls, [native], "nothing rings that the app no longer owns")
        // A late refusal has nothing to end.
        let other = await XauCallKit.settled(UUID(), patience: 0.05, drop: dropped.add) { answer = $0 }
        XCTAssertFalse(other)
        answer?(CocoaError(.userCancelled))
        XCTAssertEqual(dropped.calls, [native])
    }

    func testResetDuringPendingReportForgetsTheCallAndNotifiesOnce() {
        let calls = fresh()
        let key = CallLedger.Key(chat: UUID(), id: "waiting")
        var ended: [CallLedger.Key] = []
        calls.handlers.end = { ended.append($0) }
        XCTAssertNotNil(calls.ledger.incoming(key, name: nil))
        calls.reset()
        calls.reset()
        XCTAssertEqual(ended, [key])
        XCTAssertEqual(origins, [Ended(key: key, origin: .reset)])
        XCTAssertNil(calls.ledger.current)
        XCTAssertNil(calls.ledger.native)
        XCTAssertNil(calls.ledger.incoming(key, name: nil))
    }

    func testAResetOfTheSystemTellsTheEngineAndLeavesNoCall() async throws {
        let calls = fresh()
        var ended: [CallLedger.Key] = []
        calls.handlers.end = { ended.append($0) }
        calls.reset()
        XCTAssertEqual(ended, [], "nothing to tell without a call")
        let key = CallLedger.Key(chat: UUID(), id: "f")
        let native = try await ring(calls, key)
        calls.reset()
        XCTAssertEqual(ended, [key])
        XCTAssertNil(calls.ledger.current)
        calls.reset()
        XCTAssertEqual(ended, [key], "told once")
        // A real reset leaves no call in the system; this one still rings.
        // An action for it still goes through the delegate.
        let taken = await request(CXEndCallAction(call: native))
        XCTAssertTrue(taken)
        let over = await eventually { self.observer.calls.allSatisfy(\.hasEnded) }
        XCTAssertTrue(over, "the delegate performed the end action")
        XCTAssertEqual(ended, [key], "ending it afterwards tells the engine nothing more")
        XCTAssertEqual(origins, [Ended(key: key, origin: .reset)])
    }

    func testConfigurationKeepsCallsPrivate() {
        let value = XauCallKit.configuration
        XCTAssertFalse(value.includesCallsInRecents)
        XCTAssertFalse(value.supportsVideo)
        XCTAssertEqual(value.supportedHandleTypes, [.generic])
        XCTAssertEqual(value.maximumCallGroups, 1)
        XCTAssertEqual(value.maximumCallsPerCallGroup, 1)
    }

    // Without the VoIP background mode the system never answers the report.
    // Whatever it does, the adapter returns and owns no call it cannot show.
    func testAReportTheSystemIgnoresOrRefusesLeavesNoCallBehind() async {
        let calls = fresh()
        let key = CallLedger.Key(chat: UUID(), id: "c")
        let started = Date()
        let shown = await calls.incoming(key, name: nil)
        XCTAssertLessThan(Date().timeIntervalSince(started), XauCallKit.patience + 2)
        if shown {
            XCTAssertEqual(calls.ledger.current, key)
            calls.ended(key)
        }
        XCTAssertNil(calls.ledger.current)
    }

    func testSystemShowsOneIncomingCallAndDropsItWhenTheCallerCancels() async throws {
        let calls = fresh()
        let key = CallLedger.Key(chat: UUID(), id: "a")
        let native = try await ring(calls, key)
        let repeated = await calls.incoming(key, name: nil)
        XCTAssertFalse(repeated)
        let seen = await eventually { self.observer.calls.contains { $0.uuid == native } }
        // Only the system dropping the call excuses the rest. A call the
        // adapter ended by itself is a failure below.
        try XCTSkipIf(origins == [Ended(key: key, origin: .system)],
                      "This runtime's call service ended the ringing call by itself")
        XCTAssertEqual(origins, [], "the adapter ended nothing")
        XCTAssertTrue(seen, "the system knows the call")
        XCTAssertEqual(observer.calls.filter { !$0.hasEnded }.map(\.uuid), [native], "one call, and it is this one")

        calls.ended(key)
        let over = await eventually { self.observer.calls.allSatisfy(\.hasEnded) }
        XCTAssertTrue(over)
        XCTAssertNil(calls.ledger.current)
        let late = await calls.incoming(key, name: nil)
        XCTAssertFalse(late)
    }

    func testHangingUpInTheAppTellsTheEngineOnce() async throws {
        let calls = fresh()
        var ended: [CallLedger.Key] = []
        calls.handlers.end = { ended.append($0) }
        let key = CallLedger.Key(chat: UUID(), id: "b")
        _ = try await ring(calls, key)
        await calls.hangUp(key)
        _ = await eventually { !ended.isEmpty }
        XCTAssertEqual(ended, [key])
        XCTAssertEqual(origins, [Ended(key: key, origin: .app)], "asked for by the app")
        calls.ended(key)
        XCTAssertEqual(ended, [key])
        let over = await eventually { self.observer.calls.allSatisfy(\.hasEnded) }
        XCTAssertTrue(over)
    }

    func testAnEndTheAppDidNotAskForIsTheSystems() async throws {
        let calls = fresh()
        let key = CallLedger.Key(chat: UUID(), id: "g")
        let native = try await ring(calls, key)
        // As the system screen does it: an end action through another controller.
        _ = await request(CXEndCallAction(call: native))
        _ = await eventually { !self.origins.isEmpty }
        XCTAssertEqual(origins, [Ended(key: key, origin: .system)])
        XCTAssertNil(calls.ledger.current)
    }

    func testAnsweringOnTheSystemScreenAsksTheEngineOnce() async throws {
        let calls = fresh()
        var asked: [CallLedger.Key] = []
        var ended: [CallLedger.Key] = []
        calls.handlers.answer = { asked.append($0); return true }
        calls.handlers.end = { ended.append($0) }
        let key = CallLedger.Key(chat: UUID(), id: "d")
        let native = try await ring(calls, key)
        try await answerOnTheSystemScreen(native, key)
        _ = await eventually { !asked.isEmpty }
        XCTAssertEqual(asked, [key])
        // Answering again inside the app reaches the engine no second time.
        await calls.answer(key)
        // Measured on the iOS 26.3 simulator: 36 ms after the answer is
        // fulfilled the system sends an end action for the same call,
        // without ever activating the audio session. Where that happens
        // the rest cannot be checked; anywhere else it is.
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(asked, [key], "one answer reaches the engine")
        defer { calls.ended(key) }
        // Only an end action the app never asked for excuses the rest:
        // the adapter ending the answered call fails here.
        try XCTSkipIf(origins == [Ended(key: key, origin: .system)],
                      "This runtime's call service ends an answered call by itself, before any audio")
        XCTAssertEqual(origins, [], "the adapter ended nothing")
        XCTAssertEqual(ended, [])
        XCTAssertEqual(calls.ledger.current, key, "answered and still the app's call")
    }

    func testAnAnswerTheAppAlreadyReportedIsNotEndedAgain() async throws {
        let calls = fresh()
        var ended: [CallLedger.Key] = []
        let key = CallLedger.Key(chat: UUID(), id: "h")
        // The app closes the call itself, with a message for the user.
        var asked = false
        calls.handlers.answer = { calls.ended($0, failed: true); asked = true; return false }
        calls.handlers.end = { ended.append($0) }
        let native = try await ring(calls, key)
        try await answerOnTheSystemScreen(native, key)
        let reached = await eventually { asked }
        XCTAssertTrue(reached)
        XCTAssertEqual(ended, [], "the message stays on screen")
        XCTAssertNil(calls.ledger.current)
    }

    func testAnAnswerTheEngineCannotHonourEndsTheCall() async throws {
        let calls = fresh()
        var ended: [CallLedger.Key] = []
        calls.handlers.answer = { _ in false }
        calls.handlers.end = { ended.append($0) }
        let key = CallLedger.Key(chat: UUID(), id: "e")
        let native = try await ring(calls, key)
        try await answerOnTheSystemScreen(native, key)
        let closed = await eventually { calls.ledger.current == nil }
        XCTAssertTrue(closed, "nothing stays answered without the engine")
        XCTAssertEqual(ended, [key], "the app's own call ends with it: the system no longer shows it")
        XCTAssertEqual(origins, [Ended(key: key, origin: .app)])
        let over = await eventually { self.observer.calls.allSatisfy(\.hasEnded) }
        XCTAssertTrue(over)
    }
}

private final class Dropped: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [UUID] = []
    var calls: [UUID] { lock.lock(); defer { lock.unlock() }; return values }
    var add: @Sendable (UUID) -> Void { { [self] in lock.lock(); values.append($0); lock.unlock() } }
}
