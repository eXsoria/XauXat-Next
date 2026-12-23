import XCTest
import Security
@testable import XauXatNext

final class ConversationArchiveTests: XCTestCase {
    private let identity = DirectIdentity(environment: UUID(), profile: UUID(), conversation: UUID())

    func testIsolationReplacingASlotAndMissingIdentity() throws {
        let entry = ConversationArchive.Entry(number: 2, identity: identity)
        let archive = try XCTUnwrap(ConversationArchive().changing(entry, archived: true))
        let copy = try JSONDecoder().decode(ConversationArchive.self, from: JSONEncoder().encode(archive))
        XCTAssertTrue(copy.valid)
        XCTAssertTrue(copy.hides(number: 2, identity: identity))
        XCTAssertTrue(copy.hides(number: 2, identity: nil))
        XCTAssertFalse(copy.hides(number: 1, identity: nil))
        for other in [
            DirectIdentity(environment: UUID(), profile: identity.profile, conversation: identity.conversation),
            DirectIdentity(environment: identity.environment, profile: UUID(), conversation: identity.conversation),
            DirectIdentity(environment: identity.environment, profile: identity.profile, conversation: UUID())
        ] {
            XCTAssertFalse(copy.hides(number: 2, identity: other))
            XCTAssertNil(copy.changing(.init(number: 2, identity: other), archived: false))
        }
        XCTAssertNil(copy.changing(entry, archived: true))
        XCTAssertNil(copy.changing(.init(number: 1, identity: identity), archived: true))
        XCTAssertNil(ConversationArchive().changing(.init(number: 0, identity: identity), archived: true))
        XCTAssertEqual(copy.changing(entry, archived: false), ConversationArchive())
    }

    #if DEBUG
    // Test accounts use a dedicated random identifier, never the default profile.
    private func clean(_ id: UUID) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "pt.exsoria.xauxat.next.profile.v1",
            kSecAttrAccount as String: "test-\(id.uuidString)",
            kSecAttrSynchronizable as String: false
        ]
        SecItemDelete(query as CFDictionary)
    }

    @MainActor
    private func open(_ id: UUID, _ pin: String) async -> XauProfile {
        let profile = XauProfile(testProfile: id)
        await profile.load()
        await profile.submit(displayName: "Perfil de teste", pin: pin, access: nil, agreed: true)
        return profile
    }

    @MainActor
    func testArchiveHidesOnlySelectedSlotSurvivesReopeningAndRequiresFreshGrant() async throws {
        let id = UUID()
        defer { clean(id) }
        let pin = String(Int.random(in: 100_000...899_999))
        let target = ConversationArchive.Entry(number: 1, identity: identity)
        let first = await open(id, pin)
        XCTAssertNotNil(first.name)
        let directory = XauConversations(access: nil)
        await directory.activate(first)
        XCTAssertEqual(directory.sessions.count, XauContactSlots.count)
        let chat = try XCTUnwrap(directory.sessions.first)
        guard case .archived = await first.authenticateArchive(pin: pin, hiding: target, current: { true }) else {
            return XCTFail("Archive write failed")
        }
        XCTAssertTrue(chat.isArchived)
        XCTAssertFalse(directory.sessions.contains { $0 === chat })
        XCTAssertEqual(directory.available()?.localNumber, 2)
        XCTAssertEqual(directory.sessions.count, XauContactSlots.count - 1)
        let denied = await first.unarchive(target, grant: UUID())
        XCTAssertFalse(denied)
        directory.lock()
        first.lock()
        XCTAssertTrue(first.archive.entries.isEmpty)
        let second = await open(id, pin)
        await directory.activate(second)
        XCTAssertEqual(second.archive.entries, [target])
        XCTAssertEqual(directory.available()?.localNumber, 2)
        guard case let .management(grant) = await second.authenticateArchive(pin: pin, hiding: nil, current: { true }) else {
            return XCTFail("Management failed")
        }
        second.closeArchive(grant)
        let expired = await second.unarchive(target, grant: grant)
        XCTAssertFalse(expired)
        guard case let .management(fresh) = await second.authenticateArchive(pin: pin, hiding: nil, current: { true }) else {
            return XCTFail("Reauthentication failed")
        }
        let saved = await second.unarchive(target, grant: fresh)
        XCTAssertTrue(saved)
        XCTAssertEqual(directory.available()?.localNumber, 1)
        directory.lock()
        second.lock()
        XCTAssertFalse(second.managesArchive(fresh))
        let third = await open(id, pin)
        XCTAssertNotNil(third.name)
        XCTAssertTrue(third.archive.entries.isEmpty)
    }

    @MainActor
    func testCancelledOrInvalidTargetCannotApplyAfterVerification() async {
        let id = UUID()
        defer { clean(id) }
        let pin = String(Int.random(in: 100_000...899_999))
        let profile = await open(id, pin)
        let entry = ConversationArchive.Entry(number: 3, identity: identity)
        var checks = 0
        let result = await profile.authenticateArchive(pin: pin, hiding: entry) {
            checks += 1
            return checks == 1
        }
        guard case .failure = result else { return XCTFail("Stale target was accepted") }
        XCTAssertEqual(checks, 2)
        XCTAssertTrue(profile.archive.entries.isEmpty)
        let reopened = await open(id, pin)
        XCTAssertTrue(reopened.archive.entries.isEmpty)
    }

    @MainActor
    func testFailedAttemptsAreSharedWithAppLockAndSurviveRestart() async {
        let id = UUID()
        defer { clean(id) }
        let pin = String(Int.random(in: 100_000...899_999))
        let profile = await open(id, pin)
        XCTAssertNotNil(profile.name)
        for attempt in 0..<3 {
            let target = attempt == 1 ? ConversationArchive.Entry(number: 1, identity: identity) : nil
            let result = await profile.authenticateArchive(pin: "999999", hiding: target, current: { true })
            guard case .failure = result else { return XCTFail("Wrong PIN was accepted") }
        }
        XCTAssertTrue(profile.archive.entries.isEmpty)
        profile.lock()
        let locked = await open(id, pin)
        XCTAssertNil(locked.name)
        XCTAssertTrue(locked.warning?.contains("Aguarda") == true)
    }
    #endif
}
