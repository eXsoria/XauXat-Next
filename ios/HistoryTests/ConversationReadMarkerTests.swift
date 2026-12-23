import XCTest
import Security
@testable import XauXatNext

final class ConversationReadMarkerTests: XCTestCase {
    private let identity = DirectIdentity(environment: UUID(), profile: UUID(), conversation: UUID())

    private func row(_ number: UInt8, _ state: XauHistory.State = .received) -> XauHistory.Message {
        XauHistory.Message(id: Data(repeating: number, count: 16), text: "Olá", state: state)
    }

    func testContactRetirementIsSerializedAfterPendingMarksAndScopedToOneAccount() async throws {
        let next = DirectIdentity(environment: identity.environment, profile: identity.profile, conversation: UUID())
        var first = await ConversationReadMarker.load(identity)
        var second = await ConversationReadMarker.load(next)
        defer {
            SecItemDelete(first.query as CFDictionary)
            SecItemDelete(second.query as CFDictionary)
        }
        let rows = [row(3)]
        let tail = try XCTUnwrap(first.tail(in: rows))
        let other = try XCTUnwrap(second.tail(in: rows))
        XCTAssertTrue(first.mark(tail, in: rows))
        XCTAssertTrue(second.mark(other, in: rows))
        try await ConversationReadMarker.discardForDeletedContact(identity)
        try await ConversationReadMarker.discardForDeletedContact(identity)
        let removed = await ConversationReadMarker.load(identity)
        let retained = await ConversationReadMarker.load(next)
        XCTAssertEqual(removed.unread(in: rows), 1)
        XCTAssertEqual(retained.unread(in: rows), 0)
    }

    func testCountsOnlyIncomingAndPersistsAcrossImmediateReopen() async throws {
        var marker = await ConversationReadMarker.load(identity)
        defer { SecItemDelete(marker.query as CFDictionary) }
        let first = [row(1), row(2), row(2, .queued)]
        XCTAssertEqual(marker.unread(in: first), 2)
        XCTAssertEqual(marker.unread(in: [row(3, .read), row(4, .accepted)]), 0)
        XCTAssertNil(marker.tail(in: []))
        let seen = try XCTUnwrap(marker.tail(in: first))
        XCTAssertTrue(marker.mark(seen, in: first))
        XCTAssertFalse(marker.mark(seen, in: first))
        var reopened = await ConversationReadMarker.load(identity)
        XCTAssertEqual(reopened.unread(in: first), 0)
        XCTAssertNil(reopened.tail(in: first))

        // Receipt churn and a repeated ID from the other direction must not
        // move the marker. Only the new received message is unread.
        let second = [row(1), row(2), row(4, .delivered), row(3), row(2, .read)]
        XCTAssertEqual(reopened.unread(in: second), 1)
        let latest = try XCTUnwrap(reopened.tail(in: second))
        XCTAssertTrue(reopened.mark(latest, in: second))
        let restored = await ConversationReadMarker.load(identity)
        XCTAssertEqual(restored.unread(in: second), 0)
        XCTAssertEqual(restored.unread(in: [row(6), row(7)]), 2)
    }

    func testReadingOrdinaryRowsNeverOpensATimerOrAnchorsTheMarkerToIt() async throws {
        var marker = await ConversationReadMarker.load(identity)
        defer { SecItemDelete(marker.query as CFDictionary) }
        var timed = row(2)
        timed.timed = try JSONDecoder().decode(ConversationTimed.self, from: Data(
            #"{"ttl":30,"expires_at":null}"#.utf8))
        let rows = [row(1), timed, row(3)]
        XCTAssertEqual(marker.unread(in: rows), 3)
        XCTAssertNil(marker.tail(in: [timed]))
        XCTAssertTrue(marker.mark(try XCTUnwrap(marker.tail(in: rows)), in: rows))
        let reopened = await ConversationReadMarker.load(identity)
        XCTAssertEqual(reopened.unread(in: rows), 1)
        XCTAssertNil(reopened.tail(in: rows))
        timed.timed = try JSONDecoder().decode(ConversationTimed.self, from: Data(
            #"{"ttl":30,"expires_at":1800000030}"#.utf8))
        XCTAssertEqual(reopened.unread(in: [row(1), timed, row(3)]), 0)
        XCTAssertEqual(reopened.unread(in: [row(1), row(3)]), 0)
    }

    func testNeverConsumeUnseenRowsOrReuseAnOldSession() async throws {
        var marker = await ConversationReadMarker.load(identity)
        let rows = [row(1)]
        let tail = try XCTUnwrap(marker.tail(in: rows))
        XCTAssertNil(tail.visible(end: 410, height: 400))
        XCTAssertNil(tail.visible(end: 0, height: 400))
        XCTAssertNil(tail.visible(end: 0.1, height: 0))
        XCTAssertEqual(tail.visible(end: 400, height: 400), tail)
        XCTAssertFalse(marker.mark(tail, in: rows + [row(2)]))
        XCTAssertEqual(marker.unread(in: rows + [row(2)]), 2)
        var reopened = await ConversationReadMarker.load(identity)
        XCTAssertFalse(reopened.mark(tail, in: rows))
        XCTAssertEqual(reopened.unread(in: rows), 1)
    }

    func testSamePeerMessageIDCannotCrossIdentityBoundaries() async throws {
        var marker = await ConversationReadMarker.load(identity)
        defer { SecItemDelete(marker.query as CFDictionary) }
        let rows = [row(1)]
        let tail = try XCTUnwrap(marker.tail(in: rows))
        XCTAssertTrue(marker.mark(tail, in: rows))
        for other in [
            DirectIdentity(environment: UUID(), profile: identity.profile, conversation: identity.conversation),
            DirectIdentity(environment: identity.environment, profile: UUID(), conversation: identity.conversation),
            DirectIdentity(environment: identity.environment, profile: identity.profile, conversation: UUID())
        ] {
            var isolated = await ConversationReadMarker.load(other)
            XCTAssertFalse(isolated.mark(tail, in: rows))
            XCTAssertEqual(isolated.unread(in: rows), 1)
        }
    }

    func testMalformedMarkerIsNotEvidenceOfReading() async {
        let marker = await ConversationReadMarker.load(identity)
        defer { SecItemDelete(marker.query as CFDictionary) }
        var entry = marker.query
        entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        entry[kSecValueData as String] = Data([1])
        XCTAssertEqual(SecItemAdd(entry as CFDictionary, nil), errSecSuccess)
        let restored = await ConversationReadMarker.load(identity)
        XCTAssertEqual(restored.unread(in: [row(1)]), 1)
    }

    func testErasurePreservesLastReadAcrossFailureImmediateLockAndSecondDeletion() async throws {
        var marker = await ConversationReadMarker.load(identity)
        defer { SecItemDelete(marker.query as CFDictionary) }
        let read = [row(1), row(2), row(3), row(3, .accepted)]
        let seen = try XCTUnwrap(marker.tail(in: read))
        XCTAssertTrue(marker.mark(seen, in: read))
        let rows = read + [row(4)]
        XCTAssertNil(marker.prepareToErase(row(3, .accepted).rowID, in: rows))
        XCTAssertNil(marker.prepareToErase(row(4).rowID, in: rows))
        XCTAssertEqual(marker.unread(in: rows), 1)
        let checkpoint = try XCTUnwrap(marker.prepareToErase(row(3).rowID, in: rows))
        let prepared = await checkpoint.persist()
        XCTAssertNotNil(prepared)
        let failed = await ConversationReadMarker.load(identity)
        XCTAssertEqual(failed.unread(in: rows), 1)
        XCTAssertNil(failed.tail(in: read))
        let after = [row(1), row(2), row(3, .accepted), row(4)]
        let reopened = await ConversationReadMarker.load(identity)
        XCTAssertEqual(reopened.unread(in: after), 1)
        XCTAssertNil(reopened.tail(in: Array(after.dropLast())))
        let second = try XCTUnwrap(reopened.prepareToErase(row(2).rowID, in: after))
        let persisted = await second.persist()
        XCTAssertNotNil(persisted)
        let final = await ConversationReadMarker.load(identity)
        XCTAssertEqual(final.unread(in: [row(1), row(4), row(5)]), 2)
        XCTAssertEqual(final.unread(in: [row(4), row(5)]), 2)
        XCTAssertNil(final.tail(in: [row(1), row(3, .accepted)]))
    }

    func testLockedKeychainDoesNotAuthorizeErasureAndCanBeRetried() async throws {
        var marker = await ConversationReadMarker.load(identity)
        defer { SecItemDelete(marker.query as CFDictionary) }
        let read = [row(1), row(2), row(3)]
        XCTAssertTrue(marker.mark(try XCTUnwrap(marker.tail(in: read)), in: read))
        let rows = read + [row(4)]
        let checkpoint = try XCTUnwrap(marker.prepareToErase(row(3).rowID, in: rows))
        let denied = await checkpoint.persist { _, _ in errSecInteractionNotAllowed }
        XCTAssertNil(denied)
        let retained = await ConversationReadMarker.load(identity)
        XCTAssertEqual(retained.unread(in: rows), 1)
        let after = [row(1), row(2), row(4)]
        // The rejected write must not become an in-memory authorization.
        XCTAssertEqual(marker.unread(in: after), 3)
        XCTAssertEqual(retained.unread(in: after), 3)
        let authorized = await checkpoint.persist()
        XCTAssertEqual(authorized?.unread(in: after), 1)
        let reopened = await ConversationReadMarker.load(identity)
        XCTAssertEqual(reopened.unread(in: after), 1)
    }
}
