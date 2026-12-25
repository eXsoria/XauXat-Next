import CallKit
import XCTest
@testable import XauXatNext

/// Talks to the real CallKit of the runtime the tests are hosted on.
@MainActor
final class XauCallKitTests: XCTestCase {
    // The app's own provider: iOS keeps a single call source per app, and a
    // second provider in the process makes the system end its calls.
    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<40 where !condition() { try? await Task.sleep(nanoseconds: 50_000_000) }
        return condition()
    }

    private func fresh() -> XauCallKit {
        let calls = XauCallKit.shared
        calls.lock()
        calls.patience = 2
        calls.handlers = .init()
        calls.claim = 20
        return calls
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
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
        if shown {
            XCTAssertEqual(calls.ledger.current, key)
            calls.ended(key)
        }
        XCTAssertNil(calls.ledger.current)
    }

    func testSystemShowsOneIncomingCallAndDropsItWhenTheCallerCancels() async throws {
        let calls = fresh()
        let observer = CXCallObserver()
        let key = CallLedger.Key(chat: UUID(), id: "a")
        let shown = await calls.incoming(key, name: nil)
        try XCTSkipUnless(shown, "This runtime refused the incoming call")
        let repeated = await calls.incoming(key, name: nil)
        XCTAssertFalse(repeated)
        // The simulator's call service may already have given up on it.
        XCTAssertLessThanOrEqual(observer.calls.filter { !$0.hasEnded }.count, 1)
        // The observer learns of the call a moment after the report.
        let seen = await eventually {
            guard let native = calls.ledger.native else { return true }
            return observer.calls.contains { $0.uuid == native }
        }
        XCTAssertTrue(seen)

        calls.ended(key)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertTrue(observer.calls.allSatisfy(\.hasEnded))
        XCTAssertNil(calls.ledger.current)
        let late = await calls.incoming(key, name: nil)
        XCTAssertFalse(late)
    }

    func testEndingFromTheSystemTellsTheEngineOnce() async throws {
        let calls = fresh()
        var ended: [CallLedger.Key] = []
        calls.handlers.end = { ended.append($0) }
        let key = CallLedger.Key(chat: UUID(), id: "b")
        let shown = await calls.incoming(key, name: "Ana")
        try XCTSkipUnless(shown, "This runtime refused the incoming call")
        await calls.hangUp(key)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(ended, [key])
        calls.ended(key)
        XCTAssertEqual(ended, [key])
        XCTAssertTrue(CXCallObserver().calls.allSatisfy(\.hasEnded))
    }

    func testAPushNobodyClaimsStopsRingingAndAnUnreadableOneNeverStays() async throws {
        let calls = fresh()
        calls.claim = 1
        let observer = CXCallObserver()
        await calls.woke(nil)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(observer.calls.allSatisfy(\.hasEnded))
        XCTAssertNil(calls.ledger.native)

        await calls.woke(CallWake(id: "p"))
        try XCTSkipUnless(calls.ledger.native != nil, "This runtime refused the incoming call")
        XCTAssertLessThanOrEqual(observer.calls.filter { !$0.hasEnded }.count, 1)
        try await Task.sleep(nanoseconds: 1_600_000_000)
        XCTAssertTrue(observer.calls.allSatisfy(\.hasEnded))
        XCTAssertNil(calls.ledger.native)
    }

    func testAnInvitationAdoptsTheCallAPushStarted() async throws {
        let calls = fresh()
        calls.claim = 0.3
        var ended: [CallLedger.Key] = []
        calls.handlers.end = { ended.append($0) }
        let observer = CXCallObserver()
        await calls.woke(CallWake(id: "q"))
        let native = try XCTUnwrap(calls.ledger.native, "This runtime refused the incoming call")
        let key = CallLedger.Key(chat: UUID(), id: "q")
        let shown = await calls.incoming(key, name: nil)
        XCTAssertTrue(shown)
        XCTAssertEqual(calls.ledger.native, native)
        try await Task.sleep(nanoseconds: 700_000_000)
        if ended.isEmpty {
            // Past the claim time and still ringing: the timer left it alone.
            XCTAssertEqual(observer.calls.filter { !$0.hasEnded }.map(\.uuid), [native])
            calls.ended(key)
            try await Task.sleep(nanoseconds: 300_000_000)
        } else {
            // The simulator's own call service gives up on a ringing call
            // within a second. It ended the adopted call by its real key,
            // which the claim timer never does.
            XCTAssertEqual(ended, [key])
        }
        XCTAssertTrue(observer.calls.allSatisfy(\.hasEnded))
        XCTAssertNil(calls.ledger.current)
    }
}
