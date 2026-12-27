import Security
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

    #if DEBUG
    func testUnlockingAnotherProfileEndsAudioBeforeTermsAreAccepted() async throws {
        let id = UUID()
        defer {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "pt.exsoria.xauxat.next.profile.v1",
                kSecAttrAccount as String: "test-\(id.uuidString)",
                kSecAttrSynchronizable as String: false
            ]
            SecItemDelete(query as CFDictionary)
        }
        let pin = String(Int.random(in: 100_000...899_999))
        let profile = XauProfile(testProfile: id)
        await profile.load()
        await profile.submit(displayName: "Perfil de teste", pin: pin, access: nil, agreed: true)
        XCTAssertNotNil(profile.name)
        profile.lock()
        let rules = try JSONEncoder().encode([
            "version": "2.0", "build": "3", "terms": "https://simplex.chat/privacy/",
            "source": "https://github.com/eXsoria/XauXat-Next/tree/" + String(repeating: "1", count: 40)
        ])
        let routers: [[String: Any]] = ["a", "b"].enumerated().map { index, letter in
            ["onion": String(repeating: letter, count: 56) + ".onion", "port": 5223,
             "pin": Data(repeating: UInt8(index + 1), count: 32).base64EncodedString()]
        }
        let config = try JSONSerialization.data(withJSONObject: ["enabled": true, "routers": routers])
        let access = try XCTUnwrap(PairedAccess(config: config, policy: rules, version: "2.0", build: "3"))
        let call = incoming()
        call.established()
        calls.suspend()
        profile.voiceCalls = calls
        XCTAssertTrue(call.audioOnly)
        await profile.submit(displayName: "", pin: pin, access: access, agreed: false)
        XCTAssertEqual(profile.stage, .approve)
        XCTAssertNil(profile.slotID)
        XCTAssertNil(calls.current)
        XCTAssertFalse(chat.holdsCall)
    }
    #endif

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
        let write = call.finishSignal(timeout: 20_000_000) {
            await withCheckedContinuation { resume = $0 }
        }
        calls.system.ledger = CallLedger()
        call.hangUp()
        XCTAssertTrue(chat.holdsCall)
        for _ in 0..<100 where chat.holdsCall { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(chat.holdsCall)
        guard let resume else { return XCTFail("write did not start") }
        let next = incoming()
        resume.resume()
        await write.value
        XCTAssertEqual(chat.heldCallID, next.id)
        calls.lock()
    }

    func testCompletionDoesNotReleaseANewerCallsHold() async {
        let old = incoming()
        let write = old.finishSignal {}
        calls.system.ledger = CallLedger()
        old.hangUp()
        let next = incoming()
        await write.value
        XCTAssertEqual(chat.heldCallID, next.id)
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
