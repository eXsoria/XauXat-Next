import XCTest
import Security
@testable import XauXatNext

final class ConversationLockTests: XCTestCase {
    private typealias Scope = ConversationLock.Scope
    private typealias Request = ConversationLock.Request
    private typealias Stamp = ConversationLock.Stamp
    private let identity = DirectIdentity(environment: UUID(), profile: UUID(), conversation: UUID())

    func testListSearchAndExportNeverReceiveProtectedRowsEvenWhileOpen() throws {
        let id = Data(repeating: 3, count: 16).base64EncodedString()
        func payload(_ text: String) throws -> PairedSnapshot {
            let row: [String: Any] = ["id": id, "text": text, "state": 0, "edited": true, "previous": ["versão"]]
            return try PairedSnapshot(data: JSONSerialization.data(withJSONObject: [
                "phase": "active", "name": "Pessoa", "link": "", "rows": [row]
            ]))
        }
        let full = try payload("Mensagem")
        let selection = try XCTUnwrap(ConversationExport(full.rows[0]))
        let previous = try XCTUnwrap(ConversationExport(full.rows[0], part: .previous(0)))
        var state = ConversationProtection(stamp: .init(id: UUID(), method: .separatePIN))
        let list = state.receive(full)
        XCTAssertEqual(list.name, "Pessoa")
        XCTAssertTrue(list.rows.isEmpty)
        XCTAssertNil(selection.text(in: list.rows))
        XCTAssertNil(previous.text(in: list.rows))
        XCTAssertNil(state.content(list))
        let route = UUID()
        state.open(route, snapshot: full)
        XCTAssertTrue(state.allows(route))
        XCTAssertFalse(state.allows(UUID()))
        XCTAssertEqual(selection.text(in: state.content(list)?.rows ?? []), "Mensagem")
        let changed = state.receive(try payload("Atualizada"))
        XCTAssertTrue(changed.rows.isEmpty)
        XCTAssertEqual(state.content(changed)?.rows.first?.text, "Atualizada")
        state.close()
        XCTAssertNil(state.route)
        XCTAssertFalse(state.allows(route))
        XCTAssertNil(state.content(changed))
        XCTAssertTrue(state.receive(full).rows.isEmpty)
    }

    func testBlockingTheContactPreservesTheLockAndRedactsEveryBackgroundUpdate() throws {
        let row: [String: Any] = [
            "id": Data(repeating: 3, count: 16).base64EncodedString(), "text": "histórico", "state": 3
        ]
        func payload(_ pending: Bool) throws -> PairedSnapshot {
            try PairedSnapshot(data: JSONSerialization.data(withJSONObject: [
                "phase": "blocked", "name": "Pessoa", "link": "", "rows": [row],
                "confirmation_pending": false, "revocation_pending": pending
            ] as [String: Any]))
        }
        var state = ConversationProtection(stamp: .init(id: UUID(), method: .appPIN))
        let local = try payload(true)
        let original = state.receive(local)
        XCTAssertTrue(original.rows.isEmpty)
        XCTAssertNil(state.content(original))
        let route = UUID()
        state.open(route, snapshot: local)
        let revoked = state.receive(try payload(false))
        XCTAssertTrue(state.allows(route))
        XCTAssertTrue(revoked.rows.isEmpty)
        XCTAssertEqual(revoked.revocationPending, false)
        XCTAssertEqual(state.content(revoked)?.rows.first?.text, "histórico")
        state.close()
        XCTAssertNil(state.content(revoked))
        XCTAssertFalse(state.allows(route))
        XCTAssertTrue(state.receive(try payload(false)).rows.isEmpty)
    }

    func testClosingWhileSavingKeepsRejectedTextSeparateFromTheNextDraft() throws {
        let route = UUID()
        let chat = try PairedSnapshot(data: JSONSerialization.data(withJSONObject: [
            "phase": "active", "name": "Pessoa", "link": "", "rows": []
        ] as [String: Any]))
        var state = ConversationProtection(stamp: .init(id: UUID(), method: .appPIN))
        state.open(route, snapshot: chat)
        var input = ConversationInput(text: "primeira")
        XCTAssertNotNil(input.submit())
        let submitted = try XCTUnwrap(input.takeSubmission())
        input.text = "seguinte"
        state.close()
        XCTAssertNil(state.content(chat))
        XCTAssertFalse(state.allows(route))
        XCTAssertFalse(input.cancelUndispatched())
        input.complete(rejecting: submitted)
        XCTAssertEqual(input.text, "seguinte")
        XCTAssertEqual(input.rejected, "primeira")
        XCTAssertFalse(input.canSubmit)
    }

    func testScopeIncludesOwnerEnvironmentProfileAndConversation() {
        let owner = UUID()
        let base = Scope(owner: owner, identity: identity)
        XCTAssertNotEqual(base, Scope(owner: UUID(), identity: identity))
        for other in [
            DirectIdentity(environment: UUID(), profile: identity.profile, conversation: identity.conversation),
            DirectIdentity(environment: identity.environment, profile: UUID(), conversation: identity.conversation),
            DirectIdentity(environment: identity.environment, profile: identity.profile, conversation: UUID())
        ] {
            XCTAssertNotEqual(base.account, Scope(owner: owner, identity: other).account)
        }
    }

    #if DEBUG
    private let profileID = UUID()
    private let appPIN = String(Int.random(in: 100_000...299_999))
    private let threadPIN = String(Int.random(in: 400_000...599_999))
    private let store = ConversationLockStore()

    private func request(_ scope: Scope, _ action: ConversationLock.Action, _ expected: Stamp? = nil) -> Request {
        Request(id: UUID(), scope: scope, session: UUID(), expected: expected, action: action)
    }

    private func keychain(_ service: String, account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrAccount as String: account,
         kSecAttrService as String: "pt.exsoria.xauxat.next." + service + ".v1",
         kSecAttrSynchronizable as String: false]
    }

    private func clean(_ scope: Scope) {
        SecItemDelete(keychain("conversation-lock", account: scope.account) as CFDictionary)
        SecItemDelete(keychain("profile", account: "test-\(profileID.uuidString)") as CFDictionary)
    }

    @MainActor private func openProfile() async throws -> (XauProfile, Scope) {
        let profile = XauProfile(testProfile: profileID)
        await profile.load()
        await profile.submit(displayName: "Perfil de teste", pin: appPIN, access: nil, agreed: true)
        return (profile, Scope(owner: try XCTUnwrap(profile.slotID), identity: identity))
    }

    @MainActor private func setup(_ scope: Scope, profile: XauProfile) async throws -> Stamp {
        let initial = request(scope, .setup)
        let owner = try await profile.verifyOwner(appPIN, for: initial)
        let stamp = try await store.apply(initial, with: .setPIN(owner, threadPIN), current: { true })
        return try XCTUnwrap(stamp)
    }

    @MainActor
    func testDeletingAContactRemovesOnlyItsOwnLockAndCanResume() async throws {
        let (profile, first) = try await openProfile()
        let other = DirectIdentity(environment: identity.environment, profile: identity.profile, conversation: UUID())
        let second = Scope(owner: first.owner, identity: other)
        defer { clean(first); clean(second) }
        _ = try await setup(first, profile: profile)
        let otherStamp = try await setup(second, profile: profile)
        try await store.discardForDeletedContact(first)
        try await store.discardForDeletedContact(first)
        let removed = try await store.stamp(for: first)
        let retained = try await store.stamp(for: second)
        XCTAssertNil(removed)
        XCTAssertEqual(retained, otherStamp)
        try await profile.verifyDeletionPIN(appPIN, owner: first.owner)
    }

    private func rejected(_ request: Request, _ credential: ConversationLock.Credential) async -> ConversationLock.Issue? {
        do {
            _ = try await store.apply(request, with: credential, current: { true })
            XCTFail("Unapproved conversation operation succeeded")
        } catch let error as ConversationLock.Issue {
            return error
        } catch {
            XCTFail("Unexpected authentication result")
        }
        return nil
    }

    @MainActor
    func testAppPINLinksOnlyThisScopeAndCannotAuthorizeAnotherRequest() async throws {
        let (profile, scope) = try await openProfile()
        defer { clean(scope) }
        let first = request(scope, .setup)
        let owner = try await profile.verifyOwner(appPIN, for: first)
        let reused = await rejected(first, .setPIN(owner, appPIN))
        XCTAssertEqual(reused, .samePIN)
        let value = try await store.apply(first, with: .app(owner), current: { true })
        let stamp = try XCTUnwrap(value)
        XCTAssertEqual(stamp.method, .appPIN)
        let archive = ConversationArchive.Entry(number: 1, identity: identity)
        guard case .archived = await profile.authenticateArchive(pin: appPIN, hiding: archive, current: { true }) else {
            return XCTFail("A separate archive operation must remain possible")
        }
        let again = try await ConversationLockStore().stamp(for: scope)
        XCTAssertEqual(again, stamp)
        let open = request(scope, .open(UUID()), stamp)
        let stale = await rejected(open, .app(owner))
        XCTAssertEqual(stale, .unavailable)
        let access = try await profile.verifyOwner(appPIN, for: open)
        let current = try await store.apply(open, with: .app(access), current: { true })
        XCTAssertEqual(current, stamp)
        let remove = request(scope, .remove, stamp)
        let wrongAction = await rejected(remove, .app(access))
        XCTAssertEqual(wrongAction, .unavailable)
        let removal = try await profile.verifyOwner(appPIN, for: remove)
        let removed = try await store.apply(remove, with: .app(removal), current: { true })
        XCTAssertNil(removed)
        XCTAssertEqual(profile.archive.entries, [archive])
    }

    @MainActor
    func testSeparatePINResetsOnSuccessAndSharesLockoutAcrossOpenRemoveAndRestart() async throws {
        let (profile, scope) = try await openProfile()
        defer { clean(scope) }
        let stamp = try await setup(scope, profile: profile)
        let open = request(scope, .open(UUID()), stamp)
        let remove = request(scope, .remove, stamp)
        let owner = try await profile.verifyOwner(appPIN, for: remove)
        let fallback = await rejected(remove, .app(owner))
        XCTAssertEqual(fallback, .unavailable)
        let first = await rejected(open, .separate(appPIN))
        XCTAssertEqual(first, .denied(.retry(2)))
        let success = try await store.apply(open, with: .separate(threadPIN), current: { true })
        XCTAssertEqual(success, stamp)
        let repeated = await rejected(open, .separate(appPIN))
        let second = await rejected(remove, .separate(appPIN))
        let third = await rejected(open, .separate(appPIN))
        XCTAssertEqual(repeated, .denied(.retry(2)))
        XCTAssertEqual(second, .denied(.retry(1)))
        guard case .some(.denied(.waiting(_))) = third else { return XCTFail("Third try must lock the PIN") }
        let (status, delay) = try await ConversationLockStore().status(open)
        XCTAssertTrue(status.blocked)
        XCTAssertEqual(delay?.length, 3600)
        let locked = await rejected(remove, .separate(threadPIN))
        guard case .some(.denied(.waiting(_))) = locked else { return XCTFail("The locked PIN cannot remove protection") }
        XCTAssertEqual(profile.pinStatus, .ready)
    }

    @MainActor private final class Counter {
        var checks = 0
    }

    @MainActor
    func testRevokedRequestCannotCommitAndOldStampCannotRemoveNewLock() async throws {
        let (profile, scope) = try await openProfile()
        defer { clean(scope) }
        let stamp = try await setup(scope, profile: profile)
        let remove = request(scope, .remove, stamp)
        let count = Counter()
        do {
            _ = try await store.apply(remove, with: .separate(threadPIN)) {
                count.checks += 1
                return count.checks == 1
            }
            XCTFail("A stale request removed the lock")
        } catch ConversationLock.Issue.unavailable {}
        let after = try await store.stamp(for: scope)
        XCTAssertEqual(after, stamp)
        _ = try await store.apply(remove, with: .separate(threadPIN), current: { true })
        let replacement = try await setup(scope, profile: profile)
        XCTAssertNotEqual(replacement, stamp)
        let stale = await rejected(remove, .separate(threadPIN))
        XCTAssertEqual(stale, .unavailable)
        let latest = try await store.stamp(for: scope)
        XCTAssertEqual(latest, replacement)
    }

    func testUnreadableRecordNeverFallsBackToUnlocked() async throws {
        let scope = Scope(owner: UUID(), identity: identity)
        defer { clean(scope) }
        var broken = keychain("conversation-lock", account: scope.account)
        broken[kSecValueData as String] = Data([0, 1, 2])
        broken[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        XCTAssertEqual(SecItemAdd(broken as CFDictionary, nil), errSecSuccess)
        do {
            _ = try await store.stamp(for: scope)
            XCTFail("Corrupt lock was ignored")
        } catch ConversationLock.Issue.unavailable {}
    }
    #endif
}
