import XCTest
import Security
@testable import XauXatNext

final class ConversationDraftTests: XCTestCase {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    private func open(_ url: URL, scope: UInt8 = 1, key: UInt8 = 2) throws -> ConversationDraft {
        try ConversationDraft(directory: url, secret: Data(repeating: key, count: 32),
                              scope: Array(repeating: scope, count: 48))
    }

    func testContactRemovalFollowsAutosaveAcrossStoresAndPreservesOtherFiles() throws {
        let first = try folder()
        let second = try folder()
        let old = try open(first)
        let other = try open(second)
        let sentinel = first.appendingPathComponent("unrelated")
        try Data([1]).write(to: sentinel)
        try other.checkpoint(ConversationInput(text: "outro"))
        try old.autosave(ConversationInput(text: "rascunho")) { _ in }
        let reopened = try open(first)
        try reopened.discardForDeletedContact()
        try reopened.discardForDeletedContact()
        XCTAssertTrue(try old.restore().text.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.appendingPathComponent("composer-v1").path))
        XCTAssertEqual(try Data(contentsOf: sentinel), Data([1]))
        XCTAssertEqual(try other.restore().text, "outro")
    }

    func testFreshConversationAndKeychainReopen() throws {
        let id = DirectIdentity(environment: UUID(), profile: UUID(), conversation: UUID())
        let scope = HistoryScope(environment: id.environment, profile: id.profile,
                                 conversation: id.conversation, paired: true)
        let directory = try scope.directory()
        defer {
            SecItemDelete(scope.query as CFDictionary)
            try? FileManager.default.removeItem(at: directory)
        }
        _ = try scope.provisionKey()
        _ = try scope.prepareDirectory(creating: true)
        let store = try ConversationDraft(identity: id)
        XCTAssertEqual(try store.restore().text, "")
        try store.checkpoint(ConversationInput(text: "texto de ensaio 🎉"))
        let reopened = try ConversationDraft(identity: id)
        XCTAssertEqual(try reopened.restore().text, "texto de ensaio 🎉")
        XCTAssertTrue(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        #if !targetEnvironment(simulator)
        let file = directory.appendingPathComponent("composer-v1")
        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual(attrs[.protectionKey] as? FileProtectionType, .complete)
        #endif
    }

    func testParagraphsSurviveReopenAndHandoffWithoutTrimming() throws {
        let root = try folder()
        let text = "  início\n" + String(repeating: "Olá 👋\n\n", count: 20) + "fim  \n"
        try open(root).checkpoint(ConversationInput(text: text))
        var restored = try open(root).restore()
        XCTAssertEqual(restored.text, text)
        XCTAssertEqual(restored.submit(), text)
        XCTAssertEqual(restored.takeSubmission(), text)
        XCTAssertEqual(restored.text, "")
        restored.complete(rejecting: text)
        XCTAssertEqual(restored.text, text)
    }

    func testFailedCheckpointCanBeRecoveredOnlyInTheSameConversationWithoutChangingTheFile() throws {
        let root = try folder()
        let store = try open(root)
        try store.checkpoint(ConversationInput(text: "última cópia"))
        let input = ConversationInput(text: String(repeating: "texto", count: 105_000), rejected: "texto recusado")
        XCTAssertThrowsError(try store.checkpoint(input))
        let copy = try store.protectedCopy(input)
        XCTAssertNil(copy.range(of: Data("texto recusado".utf8)))
        XCTAssertThrowsError(try open(root, scope: 7).restoreProtectedCopy(copy))
        XCTAssertThrowsError(try open(root, key: 8).restoreProtectedCopy(copy))
        let recovered = try open(root).restoreProtectedCopy(copy)
        XCTAssertEqual(recovered.text, input.text)
        XCTAssertEqual(recovered.rejected, input.rejected)
        XCTAssertEqual(try store.restore().text, "última cópia")
    }

    func testDifferentConversationKeyAndCorruptionAreRejected() throws {
        let root = try folder()
        let store = try open(root)
        let input = ConversationInput(text: "novo rascunho privado", rejected: "texto recusado")
        try store.checkpoint(input)
        let file = root.appendingPathComponent("composer-v1")
        var data = try Data(contentsOf: file)
        XCTAssertNil(data.range(of: Data(input.text.utf8)))
        XCTAssertNil(data.range(of: Data("texto recusado".utf8)))
        XCTAssertThrowsError(try open(root, scope: 7).restore())
        XCTAssertThrowsError(try open(root, key: 8).restore())
        data[0] ^= 1
        try data.write(to: file)
        XCTAssertThrowsError(try store.restore())
        XCTAssertEqual(try Data(contentsOf: file), data)
    }

    func testLockBarrierOrdersPendingAutosaveBeforeImmediateReopen() throws {
        let root = try folder()
        let store = try open(root)
        try store.autosave(ConversationInput(text: "primeiro")) { _ in }
        try store.checkpoint(ConversationInput(text: "último"))
        let reopened = try open(root)
        XCTAssertEqual(try reopened.restore().text, "último")
        try reopened.checkpoint(ConversationInput())
        XCTAssertEqual(try open(root).restore().text, "")
    }

    func testLockBeforeHandoffKeepsBothTextsWithoutResending() throws {
        let root = try folder()
        var input = ConversationInput(text: "anterior")
        _ = input.submit()
        input.text = "novo"
        XCTAssertTrue(input.cancelUndispatched())
        try open(root).checkpoint(input)
        var restored = try open(root).restore()
        XCTAssertFalse(restored.canSubmit)
        XCTAssertFalse(restored.saving)
        XCTAssertNil(restored.takeSubmission())
        restored.resolveRejection(keep: true)
        XCTAssertEqual(restored.text, "anterior\nnovo")
    }

    func testSendOrUncertainWriteCannotReviveTextOrEraseNextEdit() throws {
        let root = try folder()
        let store = try open(root)
        var input = ConversationInput(text: "igual")
        try store.autosave(input) { _ in }
        _ = input.submit()
        XCTAssertEqual(input.takeSubmission(), "igual")
        try store.checkpoint(input)
        XCTAssertFalse(input.cancelUndispatched())
        XCTAssertEqual(try open(root).restore().text, "")
        input.text = "igual"
        input.complete()
        try store.checkpoint(input)
        XCTAssertEqual(try open(root).restore().text, "igual")
    }

    func testRejectionAndDiscardPersistIndependentlyOfNewText() throws {
        let root = try folder()
        var input = ConversationInput(text: "anterior")
        _ = input.submit()
        let original = input.takeSubmission()
        input.text = "novo"
        input.complete(rejecting: original)
        try open(root).checkpoint(input)
        var restored = try open(root).restore()
        XCTAssertEqual(restored.text, "novo")
        XCTAssertEqual(restored.rejected, "anterior")
        restored.resolveRejection(keep: false)
        try open(root).checkpoint(restored)
        XCTAssertNil(try open(root).restore().rejected)
        XCTAssertEqual(try open(root).restore().text, "novo")
    }

    func testFailedCheckpointDoesNotReplacePreviousDraft() throws {
        let root = try folder()
        let store = try open(root)
        try store.checkpoint(ConversationInput(text: "guardado"))
        var oversized = ConversationInput(text: String(repeating: "a", count: 512 * 1024))
        XCTAssertNil(oversized.submit())
        XCTAssertNil(oversized.takeSubmission())
        XCTAssertEqual(oversized.text.utf8.count, 512 * 1024)
        XCTAssertThrowsError(try store.checkpoint(oversized))
        XCTAssertEqual(try open(root).restore().text, "guardado")
        var multibyte = ConversationInput(text: String(repeating: "á", count: 6691))
        XCTAssertNil(multibyte.submit())
        multibyte.text.removeLast()
        XCTAssertNotNil(multibyte.submit())
    }
}
