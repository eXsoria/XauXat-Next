import CryptoKit
import Security
import XCTest
@testable import XauXatNext

// Only the biometric prompt and its protected item are simulated. The iOS
// tests exercise the normal Keychain profile, derivation and sealed data.
private final class BiometricFixture: @unchecked Sendable {
    var tokens: [UUID: SymmetricKey] = [:]
    var prompts = 0
    var decline = false
    var refuseRead = false
    var cancelAfterRead = false
    var afterPrompt: (@MainActor @Sendable () -> Void)?

    func make() -> any AppBiometricRequest { Request(self) }

    final class Request: AppBiometricRequest, @unchecked Sendable {
        private let state: BiometricFixture
        private var authenticated = false
        private(set) var cancelled = false
        init(_ state: BiometricFixture) { self.state = state }
        func verify(_ reason: String) async throws {
            state.prompts += 1
            guard !state.decline else { throw AppBiometricError.cancelled }
            authenticated = true
            await state.afterPrompt?()
        }
        func enroll(_ key: SymmetricKey, id: UUID) throws {
            guard authenticated, state.tokens[id] == nil else { throw AppBiometricError.unavailable }
            state.tokens[id] = key
        }
        func read(_ id: UUID) throws -> SymmetricKey {
            guard authenticated, !state.refuseRead, let key = state.tokens[id] else {
                throw AppBiometricError.unavailable
            }
            if state.cancelAfterRead { cancel() }
            return key
        }
        func remove(_ id: UUID) throws { state.tokens.removeValue(forKey: id) }
        func cancel() { authenticated = false; cancelled = true }
    }
}

final class AppBiometricTests: XCTestCase {
    func testAppProvidesFaceIDPermissionText() throws {
        let usage = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "NSFaceIDUsageDescription") as? String)
        XCTAssertFalse(usage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    func testBindingNeedsTheOriginalItemAndSaltAndCleansUpFailedEnrollment() async throws {
        let fixture = BiometricFixture()
        let request = fixture.make()
        let key = SymmetricKey(size: .bits256)
        let salt = Data(repeating: 2, count: 16)
        try await request.verify("Test")
        fixture.refuseRead = true
        XCTAssertThrowsError(try ProfileBiometricBinding(profile: key, salt: salt, request: request))
        XCTAssertTrue(fixture.tokens.isEmpty)
        fixture.refuseRead = false
        let binding = try ProfileBiometricBinding(profile: key, salt: salt, request: request)
        XCTAssertTrue(fixture.tokens[binding.id] != key)
        XCTAssertTrue(try binding.recover(salt: salt, request: request) == key)
        XCTAssertThrowsError(try binding.recover(salt: Data(repeating: 5, count: 16), request: request))
        XCTAssertThrowsError(try binding.recover(salt: salt, request: fixture.make()))
        fixture.tokens[binding.id] = SymmetricKey(size: .bits256)
        XCTAssertThrowsError(try binding.recover(salt: salt, request: request))
    }

    #if DEBUG
    private let id = UUID()
    private let pin = String(Int.random(in: 100_000...899_999))
    private let fixture = BiometricFixture()

    override func tearDown() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "pt.exsoria.xauxat.next.profile.v1",
            kSecAttrAccount as String: "test-\(id.uuidString)",
            kSecAttrSynchronizable as String: false
        ]
        SecItemDelete(query as CFDictionary)
        super.tearDown()
    }

    @MainActor
    private func profile() async -> XauProfile {
        let profile = XauProfile(testProfile: id, biometrics: fixture.make)
        await profile.load()
        if profile.stage == .create {
            await profile.submit(displayName: "Perfil de teste", pin: pin, access: nil, agreed: true)
        }
        return profile
    }

    @MainActor
    private func enrolled() async -> XauProfile {
        let profile = await profile()
        XCTAssertFalse(profile.biometricsEnabled)
        let failure = await profile.changeBiometrics(enabled: true, pin: pin)
        XCTAssertNil(failure)
        XCTAssertTrue(profile.biometricsEnabled)
        XCTAssertEqual(fixture.prompts, 1)
        return profile
    }

    @MainActor
    func testDuressConsentAndPromotionInDisposableTestKeychainOnly() async throws {
        let primary = await profile()
        let owner = try XCTUnwrap(primary.slotID)
        let alternate = String(Int.random(in: 900_000...929_999))
        let code = String(Int.random(in: 930_000...959_999))
        let wrong = String(Int.random(in: 960_000...999_999))
        let grant = try await primary.beginPINChange(pin, owner: owner)
        let created = await primary.createAlternate(name: "Outro", pin: alternate, grant: grant)
        XCTAssertNil(created)
        let refused = await primary.setDuress(owner: owner, primary: pin, alternate: alternate,
                                              code: code, confirmation: code, acknowledged: false)
        XCTAssertNotNil(refused)
        XCTAssertFalse(primary.duressEnabled)
        let configured = await primary.setDuress(owner: owner, primary: pin, alternate: alternate,
                                                 code: code, confirmation: code, acknowledged: true)
        XCTAssertNil(configured)
        XCTAssertTrue(primary.duressEnabled)
        do {
            try await primary.verifyDeletionPIN(code, owner: owner)
            XCTFail("The duress credential was accepted in a settings challenge")
        } catch { XCTAssertEqual(primary.slotID, owner) }
        try await primary.verifyDeletionPIN(pin, owner: owner)
        primary.lock()
        let other = await profile()
        await other.submit(displayName: "", pin: alternate, access: nil, agreed: true)
        let kept = try XCTUnwrap(other.slotID)
        let vault = UUID(), salt = Data(repeating: 5, count: 16)
        let oldAuthority = try await other.vaultAuthority(alternate, owner: kept, vault: vault)
        let oldKey = try oldAuthority.wrappingKey(owner: kept, vault: vault, salt: salt, separate: nil)
        other.lock()
        let locked = await profile()
        await locked.submit(displayName: "", pin: wrong, access: nil, agreed: true)
        XCTAssertNil(locked.slotID)
        XCTAssertEqual(locked.pinStatus, .retry(2))
        await locked.submit(displayName: "", pin: code, access: nil, agreed: true)
        XCTAssertEqual(locked.slotID, kept)
        XCTAssertFalse(locked.isAlternate)
        XCTAssertFalse(locked.duressEnabled)
        let promoted = try await locked.vaultAuthority(code, owner: kept, vault: vault)
        XCTAssertEqual(try promoted.wrappingKey(owner: kept, vault: vault, salt: salt, separate: nil), oldKey)
        locked.lock()
        let fresh = await profile()
        await fresh.submit(displayName: "", pin: pin, access: nil, agreed: true)
        XCTAssertNil(fresh.slotID)
        await fresh.submit(displayName: "", pin: alternate, access: nil, agreed: true)
        XCTAssertTrue(fresh.isAlternate)
        XCTAssertNotEqual(fresh.slotID, kept)
        XCTAssertNotEqual(fresh.slotID, owner)
    }

    @MainActor
    func testAlternatePINOpensOnlyItsOwnProfileAndVaultAfterRelaunch() async throws {
        let primary = await profile()
        let owner = try XCTUnwrap(primary.slotID)
        let alternate = String(Int.random(in: 900_000...949_999))
        let next = String(Int.random(in: 950_000...999_999))
        let identity = DirectIdentity(environment: UUID(), profile: UUID(), conversation: UUID())
        let entry = ConversationArchive.Entry(number: 1, identity: identity)
        guard case .archived = await primary.authenticateArchive(pin: pin, hiding: entry, current: { true }) else {
            return XCTFail("Archive setup")
        }
        let vault = UUID(), salt = Data(repeating: 3, count: 16)
        let proof = try await primary.vaultAuthority(pin, owner: owner, vault: vault)
        let original = try proof.wrappingKey(owner: owner, vault: vault, salt: salt, separate: nil)

        let duplicate = try await primary.beginPINChange(pin, owner: owner)
        let rejected = await primary.createAlternate(name: "Outro", pin: pin, grant: duplicate)
        XCTAssertNotNil(rejected)
        XCTAssertFalse(primary.hasAlternate)
        let grant = try await primary.beginPINChange(pin, owner: owner)
        let created = await primary.createAlternate(name: "Outro", pin: alternate, grant: grant)
        XCTAssertNil(created)
        XCTAssertEqual(owner, primary.slotID)
        let forbidden = await primary.changeBiometrics(enabled: true, pin: pin)
        XCTAssertNotNil(forbidden)
        XCTAssertEqual(fixture.prompts, 0)
        let rotate = try await primary.beginPINChange(pin, owner: owner)
        let changed = await primary.changePIN(next, grant: rotate)
        XCTAssertNil(changed)
        primary.lock()

        let separate = await profile()
        XCTAssertFalse(separate.canUseBiometrics)
        await separate.submit(displayName: "", pin: alternate, access: nil, agreed: true)
        let second = try XCTUnwrap(separate.slotID)
        XCTAssertNotEqual(owner, second)
        XCTAssertTrue(separate.isAlternate)
        XCTAssertEqual(separate.name, "Outro")
        XCTAssertFalse(separate.archive.hides(number: 1, identity: identity))
        XCTAssertFalse(separate.sharingEnabled)
        XCTAssertNil(separate.pushIntent)
        do {
            _ = try await separate.vaultAuthority(next, owner: second, vault: vault)
            XCTFail("A different environment authorized this vault")
        } catch { XCTAssertEqual(separate.pinStatus, .retry(2)) }
        let secondProof = try await separate.vaultAuthority(alternate, owner: second, vault: vault)
        XCTAssertThrowsError(try secondProof.wrappingKey(owner: owner, vault: vault, salt: salt, separate: nil))
        XCTAssertNotEqual(try secondProof.wrappingKey(owner: second, vault: vault, salt: salt, separate: nil), original)
        separate.lock()

        let restored = await profile()
        await restored.submit(displayName: "", pin: next, access: nil, agreed: true)
        XCTAssertEqual(restored.slotID, owner)
        XCTAssertFalse(restored.isAlternate)
        XCTAssertTrue(restored.archive.hides(number: 1, identity: identity))
        let final = try await restored.vaultAuthority(next, owner: owner, vault: vault)
        XCTAssertEqual(try final.wrappingKey(owner: owner, vault: vault, salt: salt, separate: nil), original)
    }

    @MainActor
    func testIdentitySwitchAndProtectionPreserveVaultAndIsolateAlternate() async throws {
        let primary = await profile()
        let owner = try XCTUnwrap(primary.slotID)
        let alternate = String(Int.random(in: 900_000...949_999))
        let password = UUID().uuidString
        let setup = try await primary.beginPINChange(pin, owner: owner)
        let created = await primary.createAlternate(name: "Outro", pin: alternate, grant: setup)
        XCTAssertNil(created)
        let vault = UUID(), salt = Data(repeating: 7, count: 16)
        let proof = try await primary.vaultAuthority(pin, owner: owner, vault: vault)
        let key = try proof.wrappingKey(owner: owner, vault: vault, salt: salt, separate: nil)
        var disconnected = 0
        try await primary.chooseIdentity(.create("Segundo"), owner: owner, pin: pin, access: nil) {
            disconnected += 1
        }
        let second = try XCTUnwrap(primary.slotID)
        XCTAssertNotEqual(second, owner)
        XCTAssertEqual(disconnected, 1)
        XCTAssertThrowsError(try proof.wrappingKey(owner: owner, vault: vault, salt: salt, separate: nil))
        try await primary.chooseIdentity(.protect(owner, password), owner: second, pin: pin, access: nil) {}
        let visible = try await primary.identities(owner: second)
        XCTAssertEqual(visible.map(\.id), [second])
        primary.lock()

        let decoy = await profile()
        await decoy.submit(displayName: "", pin: alternate, access: nil, agreed: true)
        let decoyID = try XCTUnwrap(decoy.slotID)
        XCTAssertEqual(decoy.identityCount, 1)
        do {
            _ = try await decoy.identities(owner: decoyID, password: password)
            XCTFail("Protected identity was visible across PIN environments")
        } catch XauIdentityIssue.password {}
        decoy.lock()

        let reopened = await profile()
        await reopened.submit(displayName: "", pin: pin, access: nil, agreed: true)
        XCTAssertEqual(reopened.slotID, second)
        let matches = try await reopened.identities(owner: second, password: password)
        let token = try XCTUnwrap(matches.first?.id)
        XCTAssertNotEqual(token, owner)
        try await reopened.chooseIdentity(.open(token, password), owner: second, access: nil) {}
        XCTAssertEqual(reopened.slotID, owner)
        XCTAssertFalse(reopened.allowsExternalInbox)
        let recovered = try await reopened.vaultAuthority(pin, owner: owner, vault: vault)
        XCTAssertEqual(try recovered.wrappingKey(owner: owner, vault: vault, salt: salt, separate: nil), key)
        reopened.lock()
        await reopened.submit(displayName: "", pin: pin, access: nil, agreed: true)
        XCTAssertEqual(reopened.slotID, second)
        try await reopened.chooseIdentity(.unprotect(token, password), owner: second, pin: pin, access: nil) {}
        XCTAssertEqual(reopened.identityCount, 2)
        try await reopened.chooseIdentity(.select(owner), owner: second, access: nil) {}
        XCTAssertEqual(reopened.slotID, owner)
        XCTAssertTrue(reopened.allowsExternalInbox)
    }

    @MainActor
    func testAlternatePauseAndPINChangeKeepSeparateIdentityAndVault() async throws {
        let primary = await profile()
        let owner = try XCTUnwrap(primary.slotID)
        let old = String(Int.random(in: 900_000...949_999))
        let new = String(Int.random(in: 950_000...999_999))
        let create = try await primary.beginPINChange(pin, owner: owner)
        let created = await primary.createAlternate(name: "Outro", pin: old, grant: create)
        XCTAssertNil(created)
        primary.lock()

        let other = await profile()
        await other.submit(displayName: "", pin: old, access: nil, agreed: true)
        let second = try XCTUnwrap(other.slotID)
        XCTAssertNotEqual(owner, second)
        let vault = UUID(), salt = Data(repeating: 3, count: 16)
        let proof = try await other.vaultAuthority(old, owner: second, vault: vault)
        let original = try proof.wrappingKey(owner: second, vault: vault, salt: salt, separate: nil)
        other.lock()

        await primary.submit(displayName: "", pin: pin, access: nil, agreed: true)
        let pause = try await primary.beginPINChange(pin, owner: owner)
        let paused = await primary.manageAlternate(.pause, grant: pause)
        XCTAssertNil(paused)
        primary.lock()
        let reopened = await profile()
        await reopened.submit(displayName: "", pin: old, access: nil, agreed: true)
        XCTAssertNil(reopened.slotID)
        await reopened.submit(displayName: "", pin: pin, access: nil, agreed: true)
        XCTAssertTrue(reopened.alternatePaused)
        let unverified = try await reopened.beginPINChange(pin, owner: owner)
        let refused = await reopened.manageAlternate(.resume, grant: unverified)
        XCTAssertNotNil(refused)
        let duplicate = try await reopened.beginPINChange(pin, owner: owner)
        try await reopened.confirmAlternatePIN(old, grant: duplicate)
        let rejected = await reopened.manageAlternate(.pin(pin), grant: duplicate)
        XCTAssertNotNil(rejected)
        let change = try await reopened.beginPINChange(pin, owner: owner)
        try await reopened.confirmAlternatePIN(old, grant: change)
        let changed = await reopened.manageAlternate(.pin(new), grant: change)
        XCTAssertNil(changed)
        XCTAssertTrue(reopened.alternatePaused)
        let resume = try await reopened.beginPINChange(pin, owner: owner)
        try await reopened.confirmAlternatePIN(new, grant: resume)
        let resumed = await reopened.manageAlternate(.resume, grant: resume)
        XCTAssertNil(resumed)
        XCTAssertFalse(reopened.alternatePaused)
        XCTAssertEqual(reopened.slotID, owner)
        reopened.lock()

        let final = await profile()
        await final.submit(displayName: "", pin: old, access: nil, agreed: true)
        XCTAssertNil(final.slotID)
        await final.submit(displayName: "", pin: new, access: nil, agreed: true)
        XCTAssertEqual(final.slotID, second)
        let latest = try await final.vaultAuthority(new, owner: second, vault: vault)
        XCTAssertEqual(try latest.wrappingKey(owner: second, vault: vault, salt: salt, separate: nil), original)
    }

    @MainActor
    func testPINChangeKeepsIdentityVaultKeyArchiveAndExistingBiometry() async throws {
        let account = await enrolled()
        let owner = try XCTUnwrap(account.slotID)
        let vault = UUID(), salt = Data(repeating: 5, count: 16)
        let first = try await account.vaultAuthority(pin, owner: owner, vault: vault)
        let wrapper = try first.wrappingKey(owner: owner, vault: vault, salt: salt, separate: nil)
        let identity = DirectIdentity(environment: UUID(), profile: UUID(), conversation: UUID())
        let entry = ConversationArchive.Entry(number: 1, identity: identity)
        guard case .archived = await account.authenticateArchive(pin: pin, hiding: entry, current: { true }) else {
            return XCTFail("Archive setup")
        }
        let tokens = Set(fixture.tokens.keys)
        let next = String(Int.random(in: 900_000...999_999))
        let cancelled = try await account.beginPINChange(pin, owner: owner)
        fixture.decline = true
        let failure = await account.changePIN(next, grant: cancelled)
        XCTAssertNotNil(failure)
        fixture.decline = false
        let grant = try await account.beginPINChange(pin, owner: owner)
        let result = await account.changePIN(next, grant: grant)
        XCTAssertNil(result)
        XCTAssertEqual(tokens, Set(fixture.tokens.keys))
        XCTAssertThrowsError(try first.wrappingKey(owner: owner, vault: vault, salt: salt, separate: nil))
        account.lock()
        let reopened = await profile()
        await reopened.biometricUnlock(access: nil, automatic: false)
        XCTAssertEqual(reopened.slotID, owner)
        XCTAssertTrue(reopened.archive.hides(number: 1, identity: identity))
        reopened.lock()
        await reopened.submit(displayName: "", pin: pin, access: nil, agreed: true)
        XCTAssertNil(reopened.slotID)
        XCTAssertEqual(reopened.pinStatus, .retry(2))
        await reopened.submit(displayName: "", pin: next, access: nil, agreed: true)
        XCTAssertEqual(reopened.slotID, owner)
        let current = try await reopened.vaultAuthority(next, owner: owner, vault: vault)
        XCTAssertTrue(try current.wrappingKey(owner: owner, vault: vault, salt: salt, separate: nil) == wrapper)
        XCTAssertThrowsError(try current.wrappingKey(owner: owner, vault: vault, salt: salt, separate: next))
        let request = ConversationLock.Request(id: UUID(), scope: .init(owner: owner, identity: identity),
                                               session: UUID(), expected: nil, action: .setup)
        let proof = try await reopened.verifyOwner(next, for: request)
        XCTAssertFalse(try proof.accepts(next))
    }

    @MainActor
    func testManualLockSurvivesRepeatedBackgroundEventsUntilAnExplicitUnlock() async {
        let owner = await enrolled()
        let id = owner.slotID
        owner.lock(automatic: false)
        for _ in 0..<3 {
            owner.lock()
            await owner.biometricUnlock(access: nil, automatic: true)
            XCTAssertNil(owner.name)
            XCTAssertEqual(fixture.prompts, 1)
        }
        fixture.decline = true
        await owner.biometricUnlock(access: nil, automatic: false)
        fixture.decline = false
        owner.lock()
        await owner.biometricUnlock(access: nil, automatic: true)
        XCTAssertEqual(fixture.prompts, 2)
        XCTAssertNil(owner.slotID)
        await owner.submit(displayName: "", pin: pin, access: nil, agreed: true)
        XCTAssertEqual(owner.slotID, id)
        owner.lock()
        owner.lock()
        await owner.biometricUnlock(access: nil, automatic: true)
        XCTAssertEqual(owner.slotID, id)
        XCTAssertEqual(fixture.prompts, 3)
    }

    @MainActor
    func testManualLockDoesNotAutoUnlockAndADeclineNeverLoops() async {
        let owner = await enrolled()
        let profileID = owner.slotID
        owner.lock(automatic: false)
        await owner.biometricUnlock(access: nil, automatic: true)
        XCTAssertNil(owner.name)
        XCTAssertEqual(fixture.prompts, 1)
        await owner.biometricUnlock(access: nil, automatic: false)
        XCTAssertEqual(owner.slotID, profileID)
        owner.lock()
        fixture.decline = true
        let reopened = await profile()
        for _ in 0..<3 { await reopened.biometricUnlock(access: nil, automatic: true) }
        XCTAssertNil(reopened.name)
        XCTAssertEqual(fixture.prompts, 3)
        XCTAssertEqual(reopened.pinStatus, .ready)
        fixture.decline = false
        await reopened.biometricUnlock(access: nil, automatic: false)
        XCTAssertEqual(reopened.slotID, profileID)
    }

    @MainActor
    func testChangingModeRequiresFreshPINAndCannotBypassWrongAttempts() async {
        let owner = await profile()
        let attempt = await owner.changeBiometrics(enabled: true, pin: "999999")
        XCTAssertNotNil(attempt)
        XCTAssertEqual(fixture.prompts, 0)
        XCTAssertFalse(owner.biometricsEnabled)
        let enrolled = await owner.changeBiometrics(enabled: true, pin: pin)
        XCTAssertNil(enrolled)
        let denied = await owner.changeBiometrics(enabled: false, pin: "999999")
        XCTAssertNotNil(denied)
        XCTAssertTrue(owner.biometricsEnabled)
        owner.lock()
        let reopened = await profile()
        XCTAssertEqual(reopened.pinStatus, .retry(2))
        await reopened.biometricUnlock(access: nil, automatic: false)
        XCTAssertNil(reopened.name)
        for _ in 0..<2 {
            await reopened.submit(displayName: "", pin: "999999", access: nil, agreed: false)
        }
        XCTAssertTrue(reopened.pinStatus.blocked)
        await reopened.biometricUnlock(access: nil, automatic: false)
        XCTAssertNil(reopened.name)
        XCTAssertEqual(fixture.prompts, 1)
    }

    @MainActor
    func testMissingBiometryRequiresPINAndCanBeDisabled() async {
        let owner = await enrolled()
        let profileID = owner.slotID
        owner.lock()
        fixture.tokens.removeAll()
        await owner.biometricUnlock(access: nil, automatic: true)
        XCTAssertNil(owner.name)
        XCTAssertEqual(owner.pinStatus, .ready)
        await owner.submit(displayName: "", pin: pin, access: nil, agreed: true)
        XCTAssertEqual(owner.slotID, profileID)
        XCTAssertTrue(owner.biometricsEnabled)
        let result = await owner.changeBiometrics(enabled: false, pin: pin)
        XCTAssertNil(result)
        owner.lock()
        let reopened = await profile()
        XCTAssertFalse(reopened.biometricsEnabled)
        await reopened.biometricUnlock(access: nil, automatic: true)
        XCTAssertNil(reopened.name)
        XCTAssertEqual(fixture.prompts, 2)
    }

    @MainActor
    func testBackgroundingDuringEnrollmentOrUnlockRevokesThePrompt() async {
        let owner = await profile()
        fixture.afterPrompt = { [weak owner] in owner?.lock() }
        let cancelled = await owner.changeBiometrics(enabled: true, pin: pin)
        XCTAssertNotNil(cancelled)
        XCTAssertTrue(fixture.tokens.isEmpty)
        XCTAssertNil(owner.name)
        fixture.afterPrompt = nil
        await owner.submit(displayName: "", pin: pin, access: nil, agreed: true)
        let enabled = await owner.changeBiometrics(enabled: true, pin: pin)
        XCTAssertNil(enabled)
        owner.lock()
        fixture.afterPrompt = { [weak owner] in owner?.lock() }
        await owner.biometricUnlock(access: nil, automatic: true)
        XCTAssertNil(owner.name)
        XCTAssertNil(owner.slotID)
        XCTAssertFalse(owner.busy)
        fixture.afterPrompt = nil
        await owner.biometricUnlock(access: nil, automatic: true)
        XCTAssertNil(owner.name)
        await owner.biometricUnlock(access: nil, automatic: false)
        XCTAssertNotNil(owner.name)
    }

    @MainActor
    func testRevocationAtTheEndOfKeychainWorkPreventsCommitAndPresentation() async {
        let owner = await profile()
        fixture.cancelAfterRead = true
        let failure = await owner.changeBiometrics(enabled: true, pin: pin)
        XCTAssertNotNil(failure)
        XCTAssertTrue(fixture.tokens.isEmpty)
        XCTAssertFalse(owner.biometricsEnabled)
        fixture.cancelAfterRead = false
        let success = await owner.changeBiometrics(enabled: true, pin: pin)
        XCTAssertNil(success)
        owner.lock()
        fixture.cancelAfterRead = true
        await owner.biometricUnlock(access: nil, automatic: true)
        XCTAssertNil(owner.name)
        XCTAssertNil(owner.slotID)
    }

    @MainActor
    func testBiometricUnlockDoesNotGrantArchiveOrBypassUpdatedTerms() async throws {
        let owner = await enrolled()
        let identity = DirectIdentity(environment: UUID(), profile: UUID(), conversation: UUID())
        let entry = ConversationArchive.Entry(number: 3, identity: identity)
        guard case .archived = await owner.authenticateArchive(pin: pin, hiding: entry, current: { true }) else {
            return XCTFail("Archive setup failed")
        }
        owner.lock()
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
        await owner.biometricUnlock(access: access, automatic: true)
        XCTAssertEqual(owner.stage, .approve)
        XCTAssertNil(owner.name)
        await owner.submit(displayName: "", pin: "", access: access, agreed: true)
        XCTAssertTrue(owner.isApproved(access))
        owner.lock()
        let reopened = await profile()
        await reopened.biometricUnlock(access: access, automatic: true)
        XCTAssertTrue(reopened.isApproved(access))
        XCTAssertEqual(reopened.archive.entries, [entry])
        guard case .failure = await reopened.authenticateArchive(pin: "999999", hiding: nil, current: { true }) else {
            return XCTFail("Archive access needs the app PIN")
        }
    }
    #endif
}
