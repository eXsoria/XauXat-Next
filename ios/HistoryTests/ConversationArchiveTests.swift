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

    func testBatchArchiveValidatesTheWholeSetBeforeChangingVisibility() throws {
        let other = DirectIdentity(environment: identity.environment, profile: identity.profile, conversation: UUID())
        let first = ConversationArchive.Entry(number: 1, identity: identity)
        let second = ConversationArchive.Entry(number: 2, identity: other)
        let empty = ConversationArchive()
        XCTAssertNil(empty.archiving([]))
        XCTAssertNil(empty.archiving([first, .init(number: 1, identity: other)]))
        XCTAssertNil(empty.archiving([first, .init(number: 2, identity: identity)]))
        let batch = try XCTUnwrap(empty.archiving([first, second]))
        XCTAssertEqual(batch.entries, [first, second])
        XCTAssertNil(batch.archiving([first]))
        XCTAssertTrue(empty.entries.isEmpty)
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
        XCTAssertTrue(directory.sessions.isEmpty)
        let chat = try XCTUnwrap(directory.available())
        XCTAssertTrue(directory.available() === chat)
        XCTAssertEqual(directory.sessions.count, 1)
        guard case .archived = await first.authenticateArchive(pin: pin, hiding: target, current: { true }) else {
            return XCTFail("Archive write failed")
        }
        XCTAssertTrue(chat.isArchived)
        XCTAssertFalse(directory.sessions.contains { $0 === chat })
        XCTAssertEqual(directory.available()?.localNumber, 2)
        XCTAssertEqual(directory.sessions.count, 1)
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
    func testCorrectThirdAttemptResetsFailuresWithoutLosingArchive() async {
        let id = UUID()
        defer { clean(id) }
        let pin = String(Int.random(in: 100_000...899_999))
        let profile = await open(id, pin)
        let entry = ConversationArchive.Entry(number: 2, identity: identity)
        guard case .archived = await profile.authenticateArchive(pin: pin, hiding: entry, current: { true }) else {
            return XCTFail("Archive setup failed")
        }
        let slotID = profile.slotID
        profile.lock()
        for remaining in [2, 1] {
            let denied = await open(id, "999999")
            XCTAssertNil(denied.name)
            XCTAssertEqual(denied.pinStatus, .retry(remaining))
        }
        let accepted = await open(id, pin)
        XCTAssertNotNil(accepted.name)
        XCTAssertEqual(accepted.slotID, slotID)
        XCTAssertEqual(accepted.pinStatus, .ready)
        XCTAssertEqual(accepted.archive.entries, [entry])
        accepted.lock()
        let reopened = XauProfile(testProfile: id)
        await reopened.load()
        XCTAssertEqual(reopened.stage, .unlock)
        XCTAssertEqual(reopened.pinStatus, .ready)
    }

    @MainActor
    func testPendingApprovalPreservesNewArchiveAndCannotClearANewerFailure() async throws {
        let id = UUID()
        defer { clean(id) }
        let pin = String(Int.random(in: 100_000...899_999))
        let owner = await open(id, pin)
        let routers: [[String: Any]] = ["a", "b"].enumerated().map { index, letter in
            ["onion": String(repeating: letter, count: 56) + ".onion", "port": 5223,
             "pin": Data(repeating: UInt8(index + 1), count: 32).base64EncodedString()]
        }
        let config = try JSONSerialization.data(withJSONObject: ["enabled": true, "routers": routers])
        func access(_ build: String) throws -> PairedAccess {
            let rules = try JSONEncoder().encode([
                "version": "2.0", "build": build, "terms": "https://simplex.chat/privacy/",
                "source": "https://github.com/eXsoria/XauXat-Next/tree/" + String(repeating: "1", count: 40)
            ])
            return try XCTUnwrap(PairedAccess(config: config, policy: rules, version: "2.0", build: build))
        }
        let first = try access("1")
        let second = try access("2")
        let pending = XauProfile(testProfile: id)
        await pending.load()
        await pending.submit(displayName: "", pin: pin, access: first, agreed: false)
        XCTAssertEqual(pending.stage, .approve)
        let entry = ConversationArchive.Entry(number: 2, identity: identity)
        guard case .archived = await owner.authenticateArchive(pin: pin, hiding: entry, current: { true }) else {
            return XCTFail("Archive setup failed")
        }
        await pending.submit(displayName: "", pin: "", access: first, agreed: true)
        XCTAssertTrue(pending.isApproved(first))
        XCTAssertEqual(pending.archive.entries, [entry])
        pending.lock()
        await pending.submit(displayName: "", pin: pin, access: second, agreed: false)
        XCTAssertEqual(pending.stage, .approve)
        let denied = await open(id, "999999")
        XCTAssertEqual(denied.pinStatus, .retry(2))
        await pending.submit(displayName: "", pin: "", access: second, agreed: true)
        XCTAssertFalse(pending.isApproved(second))
        let reopened = XauProfile(testProfile: id)
        await reopened.load()
        XCTAssertEqual(reopened.pinStatus, .retry(2))
        await reopened.submit(displayName: "", pin: pin, access: first, agreed: false)
        XCTAssertTrue(reopened.isApproved(first))
        XCTAssertEqual(reopened.archive.entries, [entry])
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
            if attempt < 2 { XCTAssertEqual(profile.pinStatus, .retry(2 - attempt)) }
            else { XCTAssertEqual(profile.pinStatus, .waiting(3600)) }
        }
        XCTAssertTrue(profile.archive.entries.isEmpty)
        profile.lock()
        let locked = await open(id, pin)
        XCTAssertNil(locked.name)
        XCTAssertTrue(locked.pinStatus.blocked)
        XCTAssertTrue(locked.pinStatus.message?.contains("Aguarda") == true)
    }
    #endif
}
