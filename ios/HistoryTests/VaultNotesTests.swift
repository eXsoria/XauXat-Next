import XCTest
import Security
#if DEBUG
import CryptoKit
#endif
@testable import XauXatNext

final class VaultNotesTests: XCTestCase {
    func testBulkClearBindsNamesRevisionsAndRemainingSelectionToOneOwner() throws {
        let owner = UUID()
        let first = PersonalVault.Header(id: UUID(), title: "Teste", method: .app)
        let second = PersonalVault.Header(id: UUID(), title: first.title, method: .separate)
        let headers = [first, second]
        let ids = Set(headers.map(\.id))
        let selection = try XCTUnwrap(PersonalVault.Selection(owner: owner, headers: headers, selected: ids))
        XCTAssertEqual(selection.targets, headers)
        XCTAssertTrue(selection.warning.contains("«Teste»"))
        XCTAssertNil(PersonalVault.Selection(owner: owner, headers: [first, first], selected: [first.id]))
        XCTAssertNil(PersonalVault.Selection(owner: owner, headers: headers, selected: [UUID()]))
        XCTAssertNil(PersonalVault.Selection(owner: owner, headers: headers, selected: []))
        XCTAssertTrue(selection.current(owner: owner, headers: headers, selected: ids, completed: 0))
        XCTAssertFalse(selection.current(owner: UUID(), headers: headers, selected: ids, completed: 0))
        XCTAssertFalse(selection.current(owner: owner, headers: headers, selected: nil, completed: 0))
        XCTAssertFalse(selection.current(owner: owner, headers: headers, selected: ids, completed: 1))
        XCTAssertTrue(selection.current(owner: owner, headers: headers, selected: [second.id], completed: 1))
        let updated = try second.changing(.renewPIN, among: headers)
        XCTAssertFalse(selection.current(owner: owner, headers: [first, updated], selected: [second.id], completed: 1))
        let retry = try XCTUnwrap(PersonalVault.Selection(owner: owner, headers: headers, selected: [second.id]))
        XCTAssertNotEqual(selection.id, retry.id)
        XCTAssertEqual(retry.targets, [second])
    }

    func testLockChoiceKeepsVaultIdentityAndRejectsStaleOrSharedChanges() throws {
        let original = PersonalVault.Header(id: UUID(), title: "Teste", tint: .blue, method: .app)
        let other = PersonalVault.Header(id: UUID(), title: "Teste", method: .separate)
        let enabled = try original.changing(.individual(true), among: [original])
        XCTAssertTrue(PersonalVault.LockChange.individual(in: [enabled]))
        XCTAssertThrowsError(try enabled.changing(.individual(false), among: [enabled, other]))
        XCTAssertTrue(PersonalVault.LockChange.individual(in: [original, other]))
        XCTAssertThrowsError(try original.changing(.renewPIN, among: [original]))
        let separate = try enabled.changing(.use(.separate), among: [enabled, other])
        XCTAssertEqual(separate.id, original.id)
        XCTAssertEqual(separate.title, original.title)
        XCTAssertEqual(separate.tint, original.tint)
        XCTAssertEqual(separate.method, .separate)
        XCTAssertThrowsError(try enabled.changing(.use(.separate), among: [separate, other]))
        let linked = try separate.changing(.use(.app), among: [separate, other])
        XCTAssertEqual(linked.method, .app)
        XCTAssertNotEqual(linked.version, original.version)
        XCTAssertEqual(linked.individual, true)
        XCTAssertThrowsError(try linked.changing(.use(.app), among: [other]))
    }

    func testPlanGatesOnlyCreatingAdditionalVaults() {
        XCTAssertTrue(PersonalVault.Plan.free.canCreate(existing: 0))
        XCTAssertFalse(PersonalVault.Plan.free.canCreate(existing: 1))
        XCTAssertTrue(PersonalVault.Plan.plus.canCreate(existing: 1))
        XCTAssertNoThrow(try PersonalVault.Plan.free.checkAddition(primary: true, accountFiles: 4, file: true))
        XCTAssertThrowsError(try PersonalVault.Plan.free.checkAddition(primary: true, accountFiles: 5, file: true))
        XCTAssertNoThrow(try PersonalVault.Plan.free.checkAddition(primary: true, accountFiles: 6, file: false))
        XCTAssertThrowsError(try PersonalVault.Plan.free.checkAddition(primary: false, accountFiles: 0, file: false))
        XCTAssertNoThrow(try PersonalVault.Plan.plus.checkAddition(primary: false, accountFiles: 5, file: true))
    }

    func testOpeningEditingAndClearingFilesPreservesTheOtherVault() throws {
        let owner = UUID()
        var doc = PersonalVault.Document(owner: owner, vault: UUID())
        var other = PersonalVault.Document(owner: owner, vault: UUID())
        let asset = PersonalVault.Attachment(name: "exemplo.jpg", image: true, size: 32)
        let note = try doc.attach(asset, caption: "", key: Data(repeating: 1, count: 32))
        let second = try other.attach(asset, caption: "Olá", key: Data(repeating: 2, count: 32))
        XCTAssertThrowsError(try other.key(for: note))
        XCTAssertThrowsError(try doc.key(for: second))
        let encoded = try JSONEncoder().encode(doc)
        var restored = try JSONDecoder().decode(PersonalVault.Document.self, from: encoded)
        XCTAssertTrue(restored.matches(owner: owner, id: doc.vault))
        try restored.apply(.save(note, "Legenda"))
        XCTAssertThrowsError(try restored.key(for: note))
        XCTAssertEqual(try restored.key(for: restored.notes[0]), Data(repeating: 1, count: 32))
        try restored.apply(.delete(restored.notes))
        XCTAssertThrowsError(try restored.key(for: note))
        XCTAssertNil(restored.fileKeys)
        XCTAssertEqual(try other.key(for: second), Data(repeating: 2, count: 32))
        XCTAssertFalse(PersonalVault.Attachment(name: "../a", image: false, size: 1).valid)
        XCTAssertFalse(PersonalVault.Attachment(name: "a", image: false, size: 8_388_609).valid)
    }

    func testRestartAndStaleSelectionsAcrossVaults() throws {
        let account = UUID()
        var first = PersonalVault.Document(owner: account, vault: UUID())
        var second = PersonalVault.Document(owner: account, vault: UUID())
        try first.apply(.save(nil, "Teste α"))
        try second.apply(.save(nil, "Teste α"))
        let old = try XCTUnwrap(first.notes.first)
        let version = first.version
        try first.apply(.save(old, "Alteração"))
        XCTAssertNotEqual(first.version, version)
        let loaded = try JSONDecoder().decode(PersonalVault.Document.self, from: JSONEncoder().encode(first))
        XCTAssertEqual(first, loaded)
        XCTAssertTrue(loaded.matches(owner: account, id: first.vault))
        XCTAssertFalse(loaded.matches(owner: UUID(), id: first.vault))
        XCTAssertFalse(loaded.matches(owner: account, id: second.vault))
        XCTAssertTrue(try XCTUnwrap(loaded.notes.first).edited)
        XCTAssertThrowsError(try first.apply(.delete([old])))
        XCTAssertThrowsError(try first.apply(.save(old, "Alteração antiga")))
        XCTAssertEqual(first, loaded)
        XCTAssertEqual(second.notes.first?.text, "Teste α")
    }

    func testBatchConfirmationRequiresTheExactNotes() throws {
        var doc = PersonalVault.Document(owner: UUID(), vault: UUID())
        for value in ["Um", "Dois", "Três"] { try doc.apply(.save(nil, value)) }
        let expected = doc
        let chosen = [doc.notes[0], doc.notes[2]]
        XCTAssertThrowsError(try doc.apply(.delete([chosen[0], chosen[0]])))
        XCTAssertThrowsError(try doc.apply(.delete([])))
        XCTAssertEqual(doc, expected)
        try doc.apply(.delete(chosen))
        XCTAssertEqual(doc.notes.map(\.text), ["Dois"])
        XCTAssertEqual(try JSONDecoder().decode(PersonalVault.Document.self, from: JSONEncoder().encode(doc)).notes,
                       [expected.notes[1]])
    }

    func testMetadataHasNoNotePreview() throws {
        var item = PersonalVault.Header(id: UUID(), title: "Cofre", method: .separate)
        let start = item
        XCTAssertThrowsError(try item.rename("  ", tint: .blue))
        XCTAssertThrowsError(try item.rename(String(repeating: "a", count: 41), tint: .blue))
        XCTAssertEqual(item, start)
        try item.rename(" A  ", tint: .teal)
        XCTAssertEqual(item.title, "A")
        XCTAssertNotEqual(start.version, item.version)
        let json = try JSONEncoder().encode(item)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: json) as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["id", "version", "title", "tint", "method"])
    }

    func testRejectsEmptyAndOversizedTextWithoutChangingTheDocument() throws {
        var doc = PersonalVault.Document(owner: UUID(), vault: UUID())
        let before = doc
        for text in ["", "  \n", String(repeating: "🚲", count: 16_385)] {
            XCTAssertThrowsError(try doc.apply(.save(nil, text)))
        }
        XCTAssertEqual(doc, before)
        try doc.apply(.save(nil, String(repeating: "🚲", count: 16_384)))
        XCTAssertEqual(doc.notes.count, 1)
    }

    #if DEBUG
    @MainActor
    func testSeparateAndAppPINReopenAndRevocation() async throws {
        let id = UUID()
        let app = String(Int.random(in: 100_000...299_999))
        let pin = String(Int.random(in: 400_000...599_999))
        let nextPIN = String(Int.random(in: 600_000...799_999))
        let vault = UUID()
        let second = UUID()
        let profile = XauProfile(testProfile: id)
        await profile.load()
        await profile.submit(displayName: "Teste", pin: app, access: nil, agreed: true)
        let owner = try XCTUnwrap(profile.slotID)
        let access = try PersonalVault.Scope(owner: owner, account: profile.vaultPermit(for: owner))
        let store = VaultStore()
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
        let folder = support.appendingPathComponent("XauPersonalVaults", isDirectory: true)
        let files = [vault, second].map { item in
            let context = Data("pt.exsoria.xauxat.next.personal-vault.v1/\(owner)/\(item)".utf8)
            let name = SHA256.hash(data: context).map { String(format: "%02x", $0) }.joined()
            return folder.appendingPathComponent(name)
        }
        defer {
            for url in files { try? FileManager.default.removeItem(at: url) }
            var query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrAccount as String: "test-\(id.uuidString)",
                kSecAttrService as String: "pt.exsoria.xauxat.next.profile.v1",
                kSecAttrSynchronizable as String: false
            ]
            SecItemDelete(query as CFDictionary)
            query[kSecAttrAccount as String] = owner.uuidString
            query[kSecAttrService as String] = "pt.exsoria.xauxat.next.personal-vault.v1"
            SecItemDelete(query as CFDictionary)
        }
        let first = try await profile.vaultAuthority(app, owner: owner, vault: vault)
        do {
            _ = try await store.create(access, id: vault, previous: [], authority: first, pin: app)
            XCTFail("Accepted the app PIN as a separate PIN")
        } catch PersonalVault.Failure.samePIN {}
        let created = try await store.create(access, id: vault, previous: [], authority: first, pin: pin)
        let session = try await store.mutate(created, .save(nil, "Nota sintética"))
        do {
            _ = try await store.mutate(created, .save(nil, "Antiga"))
            XCTFail("Accepted an out-of-date revision")
        } catch PersonalVault.Failure.stale {}
        let ciphertext = try Data(contentsOf: files[0])
        XCTAssertNil(ciphertext.range(of: Data("Nota sintética".utf8)))
        XCTAssertTrue(try folder.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        let grant = try await profile.vaultAuthority(app, owner: owner, vault: second)
        let other = try await store.create(access, id: second, previous: [session.header], authority: grant, pin: nil)
        let proof = try await store.authorizeLock(access, header: session.header, pin: pin)
        let linked = try await store.changeLock(proof, previous: [session.header, other.header],
                                                change: .use(.app), authority: first)
        let protected = try await store.authorizeLock(access, header: linked, authority: first)
        let independent = try await store.changeLock(protected, previous: [linked, other.header],
                                                     change: .use(.separate), authority: first, pin: pin)
        let renew = try await store.authorizeLock(access, header: independent, pin: pin)
        let changed = try await store.changeLock(renew, previous: [independent, other.header],
                                                 change: .renewPIN, authority: first, pin: nextPIN)
        do {
            _ = try await store.changeLock(renew, previous: [independent, other.header],
                                           change: .use(.app), authority: first)
            XCTFail("Accepted an authorization issued before the new PIN")
        } catch PersonalVault.Failure.stale {}
        XCTAssertEqual(try Data(contentsOf: files[0]), ciphertext)
        let resumed = VaultStore()
        do {
            _ = try await resumed.open(access, header: changed, pin: pin)
            XCTFail("Accepted the old PIN")
        } catch PersonalVault.Failure.rejected(.retry(2)) {}
        let opened = try await resumed.open(access, header: changed, pin: nextPIN)
        XCTAssertEqual(opened.document.notes, session.document.notes)
        let reopenedOther = try await resumed.open(access, header: other.header, authority: grant)
        XCTAssertTrue(reopenedOther.document.notes.isEmpty)
        let payload = Data("Anexo de teste".utf8)
        let item = XauPickedAttachment(name: "exemplo.txt", kind: "file", data: payload, preview: nil)
        let added = try await resumed.addFile(opened, picked: item, caption: "Legenda")
        let file = try XCTUnwrap(added.document.notes.last)
        let path = files[0].appendingPathExtension(file.id.uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        XCTAssertNil(try Data(contentsOf: path).range(of: payload))
        let latest = try await resumed.open(access, header: changed, pin: nextPIN)
        let bytes = try await resumed.readFile(latest, note: file)
        XCTAssertEqual(bytes, payload)
        do {
            _ = try await resumed.readFile(reopenedOther, note: file)
            XCTFail("Accepted an attachment from another vault")
        } catch PersonalVault.Failure.stale {}
        do {
            _ = try await resumed.mutate(opened, .delete(opened.document.notes))
            XCTFail("Cleared after the selection changed")
        } catch PersonalVault.Failure.stale {}
        let batch = try XCTUnwrap(PersonalVault.Selection(owner: owner, headers: [changed, other.header],
                                                         selected: [vault, second]))
        let approved = try await resumed.authorizeClear(access, selection: batch, header: changed,
                                                       authority: nil, pin: nextPIN)
        do {
            try await resumed.clear(access, selection: batch, authorized: [approved], at: 0)
            XCTFail("Missing the other vault's consent")
        } catch PersonalVault.Failure.stale {}
        let authorized = try await resumed.authorizeClear(access, selection: batch, header: other.header,
                                                         authority: grant, pin: nil)
        let before = try await resumed.readFile(latest, note: file)
        XCTAssertEqual(before, payload)
        try await resumed.clear(access, selection: batch, authorized: [approved, authorized], at: 0)
        try await resumed.clear(access, selection: batch, authorized: [approved, authorized], at: 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path.path))
        let after = try await resumed.headers(access)
        XCTAssertEqual(after, [changed, other.header])
        do {
            _ = try await resumed.readFile(latest, note: file)
            XCTFail("Read a file after clearing")
        } catch PersonalVault.Failure.stale {}
        let afterClear = try await resumed.open(access, header: changed, pin: nextPIN)
        XCTAssertTrue(afterClear.document.notes.isEmpty)
        profile.lock()
        do {
            _ = try await resumed.mutate(opened, .delete(opened.document.notes))
            XCTFail("Accepted a write after locking the account")
        } catch is CancellationError {}
    }
    #endif
}
