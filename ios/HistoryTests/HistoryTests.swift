import XCTest
import UIKit
import Security
@testable import XauXatNext

final class HistoryTests: XCTestCase {
    @MainActor
    func testRealKeychainReopenAndLock() async throws {
        let environment = UUID(), profile = UUID(), conversation = UUID()
        let scope = HistoryScope(environment: environment, profile: profile, conversation: conversation)
        let directory = try scope.directory()
        defer {
            SecItemDelete(scope.query as CFDictionary)
            try? FileManager.default.removeItem(at: directory)
        }
        let first = XauHistory(environment: environment, profile: profile, conversation: conversation)
        do {
            try await first.create()
            XCTFail("created while locked")
        } catch XauHistory.Failure.locked {}
        try first.unlock()
        try await first.create()
        let text = "Olá, teste local 🔒"
        try await first.enqueue(text)
        NotificationCenter.default.post(name: UIApplication.willResignActiveNotification, object: nil)
        do {
            _ = try await first.messages()
            XCTFail("read after suspension")
        } catch XauHistory.Failure.locked {}
        let second = XauHistory(environment: environment, profile: profile, conversation: conversation)
        try second.unlock()
        let rows = try await second.messages()
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.text, text)
        XCTAssertEqual(rows.first?.state, .queued)
        XCTAssertEqual(rows.first?.id.count, 16)
        do {
            try await second.create()
            XCTFail("replaced existing history")
        } catch XauHistory.Failure.exists {}

        let settings = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        XCTAssertEqual(settings.isExcludedFromBackup, true)
        let current = directory.appendingPathComponent("current")
        let ciphertext = try Data(contentsOf: current)
        XCTAssertNil(ciphertext.range(of: Data(text.utf8)))
        var query = scope.query
        query[kSecReturnAttributes as String] = true
        var item: CFTypeRef?
        XCTAssertEqual(SecItemCopyMatching(query as CFDictionary, &item), errSecSuccess)
        let record = try XCTUnwrap(item as? [String: Any])
        XCTAssertEqual(record[kSecAttrAccessible as String] as? String,
                       kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)

        XCTAssertEqual(SecItemDelete(scope.query as CFDictionary), errSecSuccess)
        do {
            _ = try await second.messages()
            XCTFail("read with missing key")
        } catch XauHistory.Failure.unavailable {}
        XCTAssertTrue(try Data(contentsOf: current) == ciphertext)
    }

    @MainActor
    func testCompleteFileProtectionAfterReplacement() async throws {
        let environment = UUID(), profile = UUID(), conversation = UUID()
        let scope = HistoryScope(environment: environment, profile: profile, conversation: conversation)
        let directory = try scope.directory()
        defer {
            SecItemDelete(scope.query as CFDictionary)
            try? FileManager.default.removeItem(at: directory)
        }
        let history = XauHistory(environment: environment, profile: profile, conversation: conversation)
        try history.unlock()
        try await history.create()
        try await history.enqueue("Proteção após escrita")
        let current = directory.appendingPathComponent("current")
        let attrs = try FileManager.default.attributesOfItem(atPath: current.path)
        let protection = attrs[.protectionKey]
        #if targetEnvironment(simulator)
        // This attribute can be absent on CoreSimulator. A real device must
        // report complete protection, including after an atomic replacement.
        if protection == nil {
            throw XCTSkip("Simulator did not report file protection. Run on a passcode-protected iPhone.")
        }
        #endif
        let value = (protection as? FileProtectionType)?.rawValue ?? (protection as? String)
        XCTAssertEqual(try XCTUnwrap(value), FileProtectionType.complete.rawValue)
    }

    @MainActor
    func testInterruptedCreationRetainsOriginalKey() async throws {
        let environment = UUID(), profile = UUID(), conversation = UUID()
        let scope = HistoryScope(environment: environment, profile: profile, conversation: conversation)
        let root = try scope.directory()
        defer {
            SecItemDelete(scope.query as CFDictionary)
            try? FileManager.default.removeItem(at: root)
        }
        let staged = try scope.provisionKey()
        _ = try scope.prepareDirectory(creating: true)
        let history = XauHistory(environment: environment, profile: profile, conversation: conversation)
        try history.unlock()
        try await history.create()
        XCTAssertTrue(try scope.loadKey() == staged)
        let rows = try await history.messages()
        XCTAssertTrue(rows.isEmpty)
    }

    @MainActor
    func testInterruptedAfterPublicationRetiresPendingKeyBeforeReadOrEnqueue() async throws {
        for enqueueFirst in [false, true] {
            let environment = UUID(), profile = UUID(), conversation = UUID()
            let scope = HistoryScope(environment: environment, profile: profile, conversation: conversation)
            let root = try scope.directory()
            let current = root.appendingPathComponent("current")
            defer {
                SecItemDelete(scope.query as CFDictionary)
                try? FileManager.default.removeItem(at: root)
            }
            let initial = XauHistory(environment: environment, profile: profile, conversation: conversation)
            try initial.unlock()
            try await initial.create()
            initial.lock()
            let original = try scope.loadKey()
            // Reproduce the exact durable state after publishing current and
            // before updating the marker. Keep the actual key and ciphertext.
            let pending = [kSecAttrGeneric as String: Data([0])]
            guard SecItemUpdate(scope.query as CFDictionary, pending as CFDictionary) == errSecSuccess else {
                return XCTFail("could not stage the interrupted creation")
            }
            let reopened = XauHistory(environment: environment, profile: profile, conversation: conversation)
            try reopened.unlock()
            if enqueueFirst {
                try await reopened.enqueue("Teste após reinício")
            } else {
                let rows = try await reopened.messages()
                XCTAssertTrue(rows.isEmpty)
            }
            var attributes = scope.query
            attributes[kSecReturnAttributes as String] = true
            var item: CFTypeRef?
            XCTAssertEqual(SecItemCopyMatching(attributes as CFDictionary, &item), errSecSuccess)
            let record = try XCTUnwrap(item as? [String: Any])
            XCTAssertEqual(record[kSecAttrGeneric as String] as? Data, Data([1]))
            try FileManager.default.removeItem(at: current)
            do {
                try await reopened.create()
                XCTFail("recreated a previously authenticated history after losing its file")
            } catch XauHistory.Failure.exists {}
            XCTAssertFalse(FileManager.default.fileExists(atPath: current.path))
            XCTAssertTrue(try scope.loadKey() == original)
        }
    }
}
