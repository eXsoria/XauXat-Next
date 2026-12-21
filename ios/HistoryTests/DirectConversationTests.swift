import XCTest
import Security
import UIKit
@testable import XauXatNext

final class DirectConversationTests: XCTestCase {
    @MainActor
    func testRealSlotReopensAfterRestartAndKeepsPeersSeparate() async throws {
        let account = UUID().uuidString
        let slot = LocalThreadSlot(account: account)
        defer { SecItemDelete(slot.query as CFDictionary) }
        let first = try await slot.resolve()
        let other = DirectIdentity(environment: first.environment, profile: first.profile, conversation: UUID())
        let scopes = [first, other].map {
            HistoryScope(environment: $0.environment, profile: $0.profile, conversation: $0.conversation)
        }
        let roots = try scopes.map { try $0.directory() }
        defer {
            for scope in scopes { SecItemDelete(scope.query as CFDictionary) }
            for root in roots { try? FileManager.default.removeItem(at: root) }
        }

        let model = DirectConversation(identity: first)
        await model.open()
        XCTAssertEqual(model.stage, .ready)
        model.edit("  \n")
        XCTAssertFalse(model.canSubmit)
        model.edit("Olá")
        model.edit("Olá 🔐")
        await model.submit()
        XCTAssertEqual(model.rows.map(\.text), ["Olá 🔐"])
        XCTAssertEqual(model.rows.first?.state, .queued)
        let rowID = try XCTUnwrap(model.rows.first?.rowID)
        XCTAssertTrue(model.draft.isEmpty)
        model.edit("Rascunho")
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        model.edit("Edição tardia")
        XCTAssertEqual(model.stage, .locked)
        XCTAssertTrue(model.rows.isEmpty)
        XCTAssertTrue(model.draft.isEmpty)

        let second = DirectConversation(identity: other)
        await second.open()
        XCTAssertEqual(second.stage, .ready)
        XCTAssertTrue(second.rows.isEmpty)
        second.edit("Outra conversa")
        await second.submit()
        XCTAssertEqual(second.rows.map(\.text), ["Outra conversa"])
        second.lock()

        let restored = try await LocalThreadSlot(account: account).resolve()
        XCTAssertEqual(restored, first)
        let reopened = DirectConversation(identity: restored)
        await reopened.open()
        XCTAssertEqual(reopened.rows.map(\.text), ["Olá 🔐"])
        XCTAssertEqual(reopened.rows.first?.rowID, rowID)
        reopened.lock()

        // Losing one key must not expose the other contact or replace the file.
        XCTAssertEqual(SecItemDelete(scopes[0].query as CFDictionary), errSecSuccess)
        let inaccessible = DirectConversation(identity: first)
        await inaccessible.open()
        XCTAssertEqual(inaccessible.stage, .unavailable)
        XCTAssertTrue(inaccessible.rows.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: roots[0].appendingPathComponent("current").path))
    }

    @MainActor
    func testMissingFolderRequiresConfirmationAndPreservesEarlierHistory() async throws {
        let account = UUID().uuidString
        let slot = LocalThreadSlot(account: account)
        defer { SecItemDelete(slot.query as CFDictionary) }
        let original = try await slot.resolve()
        let scope = HistoryScope(environment: original.environment, profile: original.profile,
                                 conversation: original.conversation)
        let root = try scope.directory()
        let detached = root.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
        let manager = FileManager.default
        defer {
            SecItemDelete(scope.query as CFDictionary)
            try? manager.removeItem(at: root)
            try? manager.removeItem(at: detached)
        }

        let first = DirectConversation(identity: original)
        await first.open()
        first.edit("Histórico anterior")
        await first.submit()
        first.lock()
        let originalKey = try scope.loadKey()
        try manager.moveItem(at: root, to: detached)
        let missing = try await slot.missingDirectory(for: original)
        XCTAssertTrue(missing)
        let unchanged = try await LocalThreadSlot(account: account).resolve()
        XCTAssertEqual(unchanged, original)
        let inaccessible = DirectConversation(identity: unchanged)
        await inaccessible.open()
        XCTAssertEqual(inaccessible.stage, .unavailable)
        XCTAssertFalse(manager.fileExists(atPath: root.path))

        // A stale confirmation after a transient disappearance is refused.
        try manager.moveItem(at: detached, to: root)
        do {
            _ = try await slot.startAnother(afterConfirmationFor: original)
            XCTFail("replaced a restored conversation")
        } catch XauHistory.Failure.unavailable {}

        try manager.moveItem(at: root, to: detached)
        let replacement = try await slot.startAnother(afterConfirmationFor: original)
        XCTAssertNotEqual(replacement, original)
        let otherScope = HistoryScope(environment: replacement.environment, profile: replacement.profile,
                                      conversation: replacement.conversation)
        let otherRoot = try otherScope.directory()
        defer {
            SecItemDelete(otherScope.query as CFDictionary)
            try? manager.removeItem(at: otherRoot)
        }
        let fresh = DirectConversation(identity: replacement)
        await fresh.open()
        XCTAssertEqual(fresh.stage, .ready)
        XCTAssertTrue(fresh.rows.isEmpty)
        XCTAssertTrue(try otherScope.loadKey() != originalKey)
        fresh.lock()
        do {
            _ = try await slot.startAnother(afterConfirmationFor: original)
            XCTFail("confirmation reused")
        } catch XauHistory.Failure.unavailable {}

        try manager.moveItem(at: detached, to: root)
        let restarted = LocalThreadSlot(account: account)
        let entries = try await restarted.entries()
        XCTAssertEqual(entries, [replacement, original])
        let earlier = DirectConversation(identity: original, allowCreation: false)
        await earlier.open()
        XCTAssertEqual(earlier.rows.map(\.text), ["Histórico anterior"])
        XCTAssertTrue(try scope.loadKey() == originalKey)
        earlier.lock()
    }

    @MainActor
    func testNoReplacementWithoutConfirmedReadableKey() async throws {
        let slot = LocalThreadSlot(account: UUID().uuidString)
        defer { SecItemDelete(slot.query as CFDictionary) }
        let original = try await slot.resolve()
        let scope = HistoryScope(environment: original.environment, profile: original.profile,
                                 conversation: original.conversation)
        defer { SecItemDelete(scope.query as CFDictionary) }
        for pending in [false, true] {
            if pending { _ = try scope.provisionKey() }
            do {
                _ = try await slot.startAnother(afterConfirmationFor: original)
                XCTFail("replaced an unconfirmed or inaccessible key")
            } catch XauHistory.Failure.unavailable {}
        }
        let unchanged = try await slot.entries()
        XCTAssertEqual(unchanged, [original])
    }

    @MainActor
    func testInvalidSlotIsNeverReplaced() async throws {
        let slot = LocalThreadSlot(account: UUID().uuidString)
        defer { SecItemDelete(slot.query as CFDictionary) }
        _ = try await slot.resolve()
        let invalid = [kSecValueData as String: Data([0])]
        XCTAssertEqual(SecItemUpdate(slot.query as CFDictionary, invalid as CFDictionary), errSecSuccess)
        for _ in 0..<2 {
            do {
                _ = try await slot.resolve()
                XCTFail("replaced unreadable scope")
            } catch XauHistory.Failure.unavailable {}
        }
    }

    @MainActor
    func testNoAutomaticRetryAfterUncertainWriteOrFailedRefresh() async {
        for failRead in [true, false] {
            let history = InterruptedHistory()
            let model = DirectConversation(history: history)
            await model.open()
            history.failRead = failRead
            history.writeFailure = failRead ? nil : .refreshRequired
            model.edit("Uma vez")
            await model.submit()
            XCTAssertEqual(model.stage, .checkHistory)
            XCTAssertTrue(model.rows.isEmpty)
            XCTAssertTrue(model.draft.isEmpty)
            model.edit("Repetir")
            await model.submit()
            history.failRead = false
            await model.open()
            XCTAssertEqual(model.rows.map(\.text), ["Uma vez"])
            XCTAssertEqual(history.creations, 1)
            XCTAssertEqual(history.attempts, 1)
        }
    }

    @MainActor
    func testInvalidDraftRemainsEditableAndLockedViewRejectsLateRead() async {
        let history = InterruptedHistory()
        let model = DirectConversation(history: history)
        await model.open()
        history.writeFailure = .invalid
        model.edit("Texto demasiado longo")
        await model.submit()
        XCTAssertEqual(model.stage, .ready)
        XCTAssertEqual(model.draft, "Texto demasiado longo")
        XCTAssertNotNil(model.warning)
        model.edit("Texto")
        history.writeFailure = nil
        history.lockWhileReading = true
        await model.submit()
        XCTAssertEqual(model.stage, .locked)
        XCTAssertTrue(model.rows.isEmpty)
        XCTAssertTrue(model.draft.isEmpty)
    }

    func testDirectionDisambiguatesIdentifiersAndStatusKeepsIdentity() {
        let bytes = Data(repeating: 1, count: 16)
        let incoming = XauHistory.Message(id: bytes, text: "A", state: .received)
        let outgoing = XauHistory.Message(id: bytes, text: "B", state: .queued)
        let delivered = XauHistory.Message(id: bytes, text: "B", state: .delivered)
        XCTAssertNotEqual(incoming.rowID, outgoing.rowID)
        XCTAssertEqual(outgoing.rowID, delivered.rowID)
        XCTAssertNotEqual(outgoing.status, delivered.status)
    }
}

@MainActor
private final class InterruptedHistory: DirectHistory {
    var creations = 0
    var attempts = 0
    var failRead = false
    var lockWhileReading = false
    var writeFailure: XauHistory.Failure?
    private var rows: [XauHistory.Message] = []

    func unlock() throws {}
    func lock() {}
    func create() async throws { creations += 1 }

    func messages() async throws -> [XauHistory.Message] {
        if failRead { throw XauHistory.Failure.unavailable }
        if lockWhileReading {
            NotificationCenter.default.post(name: UIApplication.protectedDataWillBecomeUnavailableNotification,
                                            object: nil)
        }
        return rows
    }

    func enqueue(_ text: String) async throws {
        attempts += 1
        if writeFailure != .invalid {
            rows.append(.init(id: Data(repeating: 1, count: 16), text: text, state: .queued))
        }
        if let failure = writeFailure { throw failure }
    }
}
