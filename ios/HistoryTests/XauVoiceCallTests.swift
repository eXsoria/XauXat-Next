import UIKit
import XCTest
@testable import XauXatNext

/// The wiring between a call, its conversation and the system screen. The
/// conversation has no engine, so to the call it is already closed. No audio
/// and no signalling run here.
@MainActor
final class XauVoiceCallTests: XCTestCase {
    private let owner = UUID()
    private let native = UUID()
    private let calls = XauVoiceCalls()
    private let chat = PairedConversation(access: nil)

    override func setUp() async throws {
        calls.system.lock()
        calls.system.handlers = .init()
        calls.system.observe = nil
    }

    override func tearDown() async throws {
        calls.system.ledger = CallLedger()
        calls.lock()
        calls.system.handlers = .init()
        calls.system.observe = nil
    }

    private func incoming(answered: Bool = true) -> XauVoiceCall {
        let call = XauVoiceCall(owner: owner, chat: chat, center: calls, incoming: "a")
        calls.present(call)
        var ledger = CallLedger()
        _ = ledger.incoming(call.key!, name: nil, native: native)
        if answered { _ = ledger.answer(native) }
        calls.system.ledger = ledger
        return call
    }

    private func ends() async -> Bool {
        for _ in 0..<40 where calls.current != nil { try? await Task.sleep(nanoseconds: 50_000_000) }
        return calls.current == nil
    }

    func testALockKeepsOnlyTheAudioOfACallTheSystemShows() {
        let call = incoming()
        call.established()
        XCTAssertFalse(call.audioOnly, "nothing was locked yet")
        calls.suspend()
        XCTAssertTrue(calls.current === call)
        XCTAssertTrue(call.audioOnly)
        XCTAssertEqual(calls.kept?.owner, owner)
        call.checkAccess()
        XCTAssertTrue(calls.current === call, "the closed conversation does not end it")
    }

    func testALockEndsACallTheSystemDoesNotShow() {
        let call = incoming(answered: false)
        call.established()
        calls.suspend()
        XCTAssertNil(calls.current)
    }

    func testTheConversationClosingFirstStillKeepsTheCall() {
        let call = incoming()
        call.established()
        // The account locks only later, on another observer.
        chat.left(Notification(name: UIApplication.didEnterBackgroundNotification))
        XCTAssertTrue(call.audioOnly)
        call.checkAccess()
        XCTAssertTrue(calls.current === call)
    }

    func testAnotherAccountEndsAKeptCall() {
        let call = incoming()
        call.established()
        calls.suspend()
        calls.admit(owner)
        XCTAssertTrue(calls.current === call)
        calls.admit(UUID())
        XCTAssertNil(calls.current)
    }

    func testManualLockEndsEstablishedAudio() {
        let call = incoming()
        call.established()
        calls.suspend()
        let profile = XauProfile()
        profile.voiceCalls = calls
        profile.lock(automatic: false)
        XCTAssertNil(calls.current)
        XCTAssertFalse(chat.holdsCall)
    }

    func testEndTimeoutReleasesEvenIfWriteIgnoresCancellation() async {
        let call = incoming()
        var resume: CheckedContinuation<Void, Never>?
        call.finishSignal(timeout: 20_000_000) {
            await withCheckedContinuation { resume = $0 }
        }
        calls.system.ledger = CallLedger()
        call.hangUp()
        XCTAssertTrue(chat.holdsCall)
        for _ in 0..<100 where chat.holdsCall { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(chat.holdsCall)
        XCTAssertNotNil(resume)
        let next = incoming()
        resume?.resume()
        await Task.yield()
        XCTAssertEqual(chat.heldCallID, next.id)
        calls.lock()
    }

    func testBeingCoveredIsNotALock() {
        let call = incoming()
        call.established()
        chat.left(Notification(name: UIApplication.willResignActiveNotification))
        XCTAssertFalse(call.audioOnly)
    }

    func testLosingTheConversationWithoutALockEndsTheCall() {
        let call = incoming()
        call.established()
        call.checkAccess()
        XCTAssertNil(calls.current)
    }

    func testAnAnswerThatReachesTheSystemAfterTheAudioIsStillShown() {
        let call = incoming(answered: false)
        call.established()
        XCTAssertFalse(calls.system.ledger.holds(call.key!))
        XCTAssertEqual(calls.system.ledger.answer(native), call.key)
        call.established()
        XCTAssertTrue(calls.system.ledger.holds(call.key!))
        calls.suspend()
        XCTAssertTrue(calls.current === call)
    }

    func testTheAudioAsksWhetherTheSystemShowsTheCall() {
        let call = incoming()
        let audio = call.makeAudio([])
        XCTAssertFalse(audio.shown())
        XCTAssertTrue(audio.systemReady())
        call.established()
        XCTAssertTrue(audio.shown())
        calls.system.ledger = CallLedger()
        XCTAssertFalse(audio.shown())
    }

    func testAKeptCallEndsWhenTheSystemStopsShowingIt() async {
        let call = incoming()
        call.established()
        calls.suspend()
        let audio = call.makeAudio([])
        let loop = Task { try? await call.run(audio) }
        defer { loop.cancel() }
        try? await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertTrue(calls.current === call, "it goes on while the system shows it")
        calls.system.ledger = CallLedger()
        let over = await ends()
        XCTAssertTrue(over)
    }
}
