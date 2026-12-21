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
        let attrs = try FileManager.default.attributesOfItem(atPath: current.path)
        XCTAssertEqual(attrs[.protectionKey] as? FileProtectionType, FileProtectionType.complete)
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
}
