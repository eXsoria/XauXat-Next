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

    func testOnlyFlowingAudioOutlivesTheLock() {
        XCTAssertTrue(XauCallPresence.keepsAudio(connected: true, stopped: false))
        XCTAssertFalse(XauCallPresence.keepsAudio(connected: false, stopped: false))
        XCTAssertFalse(XauCallPresence.keepsAudio(connected: true, stopped: true))
    }

    func testOnlyThePositionOfTheCallWaitsForItsEnd() {
        let owner = UUID()
        XCTAssertTrue(XauCallPresence.waits(position: 3, owner: owner, call: (owner, 3)))
        XCTAssertFalse(XauCallPresence.waits(position: 2, owner: owner, call: (owner, 3)))
        XCTAssertFalse(XauCallPresence.waits(position: 3, owner: UUID(), call: (owner, 3)))
        XCTAssertFalse(XauCallPresence.waits(position: 3, owner: owner, call: nil))
    }
}
