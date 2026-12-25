import CallKit
import XCTest
@testable import XauXatNext

/// Talks to the real CallKit of the runtime the tests are hosted on.
@MainActor
final class XauCallKitTests: XCTestCase {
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
        let calls = XauCallKit(patience: 2)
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
        let calls = XauCallKit(patience: 2)
        let observer = CXCallObserver()
        let key = CallLedger.Key(chat: UUID(), id: "a")
        let shown = await calls.incoming(key, name: nil)
        try XCTSkipUnless(shown, "This runtime refused the incoming call")
        let repeated = await calls.incoming(key, name: nil)
        XCTAssertFalse(repeated)
        XCTAssertEqual(observer.calls.filter { !$0.hasEnded }.count, 1)
        XCTAssertEqual(observer.calls.first?.uuid, calls.ledger.native)

        calls.ended(key)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertTrue(observer.calls.allSatisfy(\.hasEnded))
        XCTAssertNil(calls.ledger.current)
        let late = await calls.incoming(key, name: nil)
        XCTAssertFalse(late)
    }

    func testEndingFromTheSystemTellsTheEngineOnce() async throws {
        let calls = XauCallKit(patience: 2)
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
}
