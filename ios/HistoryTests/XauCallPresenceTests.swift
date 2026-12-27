import UIKit
import XCTest
@testable import XauXatNext

final class XauCallPresenceTests: XCTestCase {
    private let resign = UIApplication.willResignActiveNotification
    private let background = UIApplication.didEnterBackgroundNotification
    private let sealed = UIApplication.protectedDataWillBecomeUnavailableNotification

    func testAConversationWithoutACallIsOpenOnlyWhileActive() {
        XCTAssertTrue(XauCallPresence.open(.active, protected: true, call: false))
        XCTAssertFalse(XauCallPresence.open(.inactive, protected: true, call: false))
        XCTAssertFalse(XauCallPresence.open(.background, protected: true, call: false))
    }

    func testACallKeepsItsConversationOnlyWhileTheAppIsCovered() {
        XCTAssertTrue(XauCallPresence.open(.inactive, protected: true, call: true))
        XCTAssertFalse(XauCallPresence.open(.background, protected: true, call: true))
    }

    func testALockedIPhoneClosesEveryConversation() {
        for state in [UIApplication.State.active, .inactive, .background] {
            XCTAssertFalse(XauCallPresence.open(state, protected: false, call: true))
        }
    }

    func testOnlyBeingCoveredSparesTheConversationOfACall() {
        XCTAssertFalse(XauCallPresence.closes(on: resign, call: true))
        XCTAssertTrue(XauCallPresence.closes(on: background, call: true))
        XCTAssertTrue(XauCallPresence.closes(on: sealed, call: true))
        for event in [resign, background, sealed] {
            XCTAssertTrue(XauCallPresence.closes(on: event, call: false))
        }
    }

    func testMicrophoneNeedsVisibleAppOrSystemCall() {
        XCTAssertTrue(XauCallPresence.canCapture(state: .active, protected: true, ready: false, held: false))
        XCTAssertFalse(XauCallPresence.canCapture(state: .inactive, protected: true, ready: false, held: false))
        XCTAssertTrue(XauCallPresence.canCapture(state: .inactive, protected: true, ready: true, held: false))
        XCTAssertFalse(XauCallPresence.canCapture(state: .inactive, protected: false, ready: true, held: false))
        XCTAssertFalse(XauCallPresence.canCapture(state: .background, protected: true, ready: true, held: false))
        XCTAssertTrue(XauCallPresence.canCapture(state: .background, protected: false, ready: true, held: true))
    }

    func testOnlyFlowingAudioOutlivesTheLock() {
        XCTAssertTrue(XauCallPresence.keepsAudio(connected: true, stopped: false, system: true))
        XCTAssertFalse(XauCallPresence.keepsAudio(connected: false, stopped: false, system: true))
        XCTAssertFalse(XauCallPresence.keepsAudio(connected: true, stopped: true, system: true))
    }

    func testACallTheSystemScreenDoesNotShowEndsWithTheLock() {
        // Refused by the system, or never reported: a locked iPhone would
        // have a live microphone and no way to see it or hang up.
        XCTAssertFalse(XauCallPresence.keepsAudio(connected: true, stopped: false, system: false))
    }

    func testOnlyThePositionOfTheCallWaitsForItsEnd() {
        let owner = UUID()
        XCTAssertTrue(XauCallPresence.waits(position: 3, owner: owner, call: (owner, 3)))
        XCTAssertFalse(XauCallPresence.waits(position: 2, owner: owner, call: (owner, 3)))
        XCTAssertFalse(XauCallPresence.waits(position: 3, owner: UUID(), call: (owner, 3)))
        XCTAssertFalse(XauCallPresence.waits(position: 3, owner: owner, call: nil))
    }

    func testOnlyALockLeavesACallItsAudioAlone() {
        XCTAssertTrue(XauCallPresence.audioOnly(kept: true, keepsAudio: true, readable: false))
        // Contact deleted, conversation archived or engine failure in the
        // foreground: unreadable, but no lock chose to keep the call.
        XCTAssertFalse(XauCallPresence.audioOnly(kept: false, keepsAudio: true, readable: false))
        XCTAssertFalse(XauCallPresence.audioOnly(kept: true, keepsAudio: false, readable: false))
        XCTAssertFalse(XauCallPresence.audioOnly(kept: true, keepsAudio: true, readable: true))
    }

    func testACallWithNothingToReadAndNoRightToItsAudioEnds() {
        XCTAssertEqual(XauCallPresence.step(readable: true, audioOnly: false, unseen: false), .signal)
        XCTAssertEqual(XauCallPresence.step(readable: false, audioOnly: true, unseen: false), .listen)
        // The system screen dropped the call after the lock: no lifecycle
        // event follows, the next step ends it.
        XCTAssertEqual(XauCallPresence.step(readable: false, audioOnly: false, unseen: false), .end)
        XCTAssertEqual(XauCallPresence.step(readable: true, audioOnly: false, unseen: true), .end)
    }

    func testAConnectedCallNoScreenShowsIsUnseen() {
        for state in [UIApplication.State.inactive, .background] {
            XCTAssertTrue(XauCallPresence.unseen(connected: true, system: false, state: state))
            XCTAssertFalse(XauCallPresence.unseen(connected: true, system: true, state: state))
            // Being answered on the system screen covers the app too.
            XCTAssertFalse(XauCallPresence.unseen(connected: false, system: false, state: state))
        }
        XCTAssertFalse(XauCallPresence.unseen(connected: true, system: false, state: .active))
    }

    func testAudioRunsBehindALockOnlyWhenTheSystemShowsIt() {
        XCTAssertTrue(XauCallPresence.runs(flowing: true, system: true, protected: false, state: .background))
        XCTAssertFalse(XauCallPresence.runs(flowing: true, system: false, protected: true, state: .background))
        XCTAssertFalse(XauCallPresence.runs(flowing: false, system: true, protected: false, state: .inactive))
        XCTAssertTrue(XauCallPresence.runs(flowing: false, system: false, protected: true, state: .inactive))
    }
}
