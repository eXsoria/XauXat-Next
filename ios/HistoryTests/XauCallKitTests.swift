import CallKit
import XCTest
@testable import XauXatNext

/// Talks to the real CallKit of the runtime the tests are hosted on, through
/// the app's own provider: a second provider in the process makes the system
/// end the calls of the first.
@MainActor
final class XauCallKitTests: XCTestCase {
    private let observer = CXCallObserver()

    private func fresh() -> XauCallKit {
        let calls = XauCallKit.shared
        calls.lock()
        calls.handlers = .init()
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
        try XCTSkipUnless(shown, "This runtime refused the incoming call")
        return try XCTUnwrap(calls.ledger.native)
    }

    private func request(_ action: CXCallAction) async -> Bool {
        await withCheckedContinuation { continuation in
            CXCallController().request(CXTransaction(action: action)) { continuation.resume(returning: $0 == nil) }
        }
    }

    func testThereIsOneProviderForTheApp() {
        XCTAssertTrue(XauCallKit.shared === XauCallKit.shared)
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
        XCTAssertTrue(seen, "the system knows the call")
        XCTAssertLessThanOrEqual(observer.calls.filter { !$0.hasEnded }.count, 1)

        calls.ended(key)
        let over = await eventually { self.observer.calls.allSatisfy(\.hasEnded) }
        XCTAssertTrue(over)
        XCTAssertNil(calls.ledger.current)
        let late = await calls.incoming(key, name: nil)
        XCTAssertFalse(late)
    }

    func testEndingFromTheSystemTellsTheEngineOnce() async throws {
        let calls = fresh()
        var ended: [CallLedger.Key] = []
        calls.handlers.end = { ended.append($0) }
        let key = CallLedger.Key(chat: UUID(), id: "b")
        _ = try await ring(calls, key)
        await calls.hangUp(key)
        _ = await eventually { !ended.isEmpty }
        XCTAssertEqual(ended, [key])
        calls.ended(key)
        XCTAssertEqual(ended, [key])
        let over = await eventually { self.observer.calls.allSatisfy(\.hasEnded) }
        XCTAssertTrue(over)
    }

    func testAnsweringOnTheSystemScreenAsksTheEngineOnce() async throws {
        let calls = fresh()
        var asked: [CallLedger.Key] = []
        calls.handlers.answer = { asked.append($0); return true }
        let key = CallLedger.Key(chat: UUID(), id: "d")
        let native = try await ring(calls, key)
        let taken = await request(CXAnswerCallAction(call: native))
        try XCTSkipUnless(taken, "This runtime had already dropped the ringing call")
        _ = await eventually { !asked.isEmpty }
        XCTAssertEqual(asked, [key])
        // Answering again inside the app asks the system nothing more. The
        // simulator's call service may end the call by itself right after,
        // so whether it is still live is not asserted here.
        await calls.answer(key)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(asked, [key], "one answer reaches the engine")
        calls.ended(key)
    }

    func testAnAnswerTheEngineCannotHonourEndsTheCall() async throws {
        let calls = fresh()
        calls.handlers.answer = { _ in false }
        let key = CallLedger.Key(chat: UUID(), id: "e")
        let native = try await ring(calls, key)
        let taken = await request(CXAnswerCallAction(call: native))
        try XCTSkipUnless(taken, "This runtime had already dropped the ringing call")
        let closed = await eventually { calls.ledger.current == nil }
        XCTAssertTrue(closed, "nothing stays answered without the engine")
        let over = await eventually { self.observer.calls.allSatisfy(\.hasEnded) }
        XCTAssertTrue(over)
    }
}
