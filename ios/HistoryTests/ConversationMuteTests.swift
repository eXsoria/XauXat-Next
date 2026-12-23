import Foundation
import XCTest
@testable import XauXatNext

final class ConversationMuteTests: XCTestCase {
    func testChatsBadgeExcludesMutedAndLockedCountsWithoutChangingUnread() {
        let unread = [4, 3, 5, 6]
        let choices: [ConversationMute] = [.audible, .muted, .audible, .unavailable]
        let count = unread.indices.reduce(0) { total, index in
            total + choices[index].badge(unread: unread[index], locked: index == 2)
        }
        XCTAssertEqual(count, 4)
        XCTAssertEqual(ConversationMute.audible.badge(unread: unread[1], locked: false), 3)
        XCTAssertEqual(ConversationMute.muted.title, "Reativar som")
        XCTAssertEqual(ConversationMute.audible.title, "Silenciar")
    }

    #if DEBUG
    func testMutePersistsOnlyForItsOwnerAndDirectIdentity() async {
        let owner = UUID()
        let identity = DirectIdentity(environment: UUID(), profile: UUID(), conversation: UUID())
        let scope = ConversationLock.Scope(owner: owner, identity: identity)
        let otherOwner = ConversationLock.Scope(owner: UUID(), identity: identity)
        let otherChat = ConversationLock.Scope(owner: owner, identity: DirectIdentity(
            environment: identity.environment, profile: identity.profile, conversation: UUID()))
        let store = ConversationMuteStore()
        let first = await store.read(scope)
        let muted = await store.change(first, for: scope)
        let reopened = ConversationMuteStore()
        let restored = await reopened.read(scope)
        let retry = await reopened.change(.unavailable, for: scope)
        let untouched = await reopened.read(otherOwner)
        let separate = await reopened.read(otherChat)
        let audible = await reopened.change(.muted, for: scope)
        let removed = await reopened.remove(scope)
        XCTAssertEqual(first, .audible)
        XCTAssertEqual(muted, .muted)
        XCTAssertEqual(restored, .muted)
        XCTAssertEqual(retry, .muted)
        XCTAssertEqual(untouched, .audible)
        XCTAssertEqual(separate, .audible)
        XCTAssertEqual(audible, .audible)
        XCTAssertTrue(removed)
    }
    #endif
}
