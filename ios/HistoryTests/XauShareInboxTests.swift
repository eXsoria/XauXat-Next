import CryptoKit
import XCTest
@testable import XauXatNext

final class XauShareInboxTests: XCTestCase {
    func testDepositWhileLockedAndClaimOnlyByReviewedSession() throws {
        let manager = FileManager.default
        let temp = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: temp) }
        let root = temp.appendingPathComponent("shared", isDirectory: true)
        let keys = temp.appendingPathComponent("private", isDirectory: true)
        let owner = UUID(), key = SymmetricKey(size: .bits256)
        func activate(_ id: UUID, _ secret: SymmetricKey) throws -> XauShareInbox {
            try XauShareInbox.activate(owner: id, key: secret, salt: Data(repeating: 3, count: 16),
                                       root: root, privateRoot: keys)
        }
        XCTAssertThrowsError(try XauShareInbox.destination(in: root))
        let original = try activate(owner, key)
        let target = try XauShareInbox.destination(in: root)
        let damaged = target.file(UUID())
        try Data().write(to: damaged)
        original.revoke()
        let item = XauSharedItem(kind: .file, name: "example.txt",
                                 data: Data("synthetic private file".utf8), comment: "test")
        try XauShareInbox.save(item, to: target)
        XCTAssertThrowsError(try XauShareInbox.save(item, to: target))
        XCTAssertThrowsError(try original.next())
        let file = target.file(item.id)
        let sealed = try Data(contentsOf: file)
        XCTAssertNil(sealed.range(of: item.data))
        XCTAssertNil(sealed.range(of: Data("example.txt".utf8)))
        XCTAssertFalse(manager.fileExists(atPath: root.appendingPathComponent(owner.uuidString).path))
        XCTAssertTrue(manager.fileExists(atPath: keys.appendingPathComponent(owner.uuidString).path))

        let other = try activate(UUID(), SymmetricKey(size: .bits256))
        XCTAssertNil(try other.next())
        XCTAssertThrowsError(try XauShareInbox.save(item, to: target))
        XCTAssertThrowsError(try activate(owner, SymmetricKey(size: .bits256)))
        XCTAssertNil(try other.next())
        let active = try activate(owner, key)
        XCTAssertThrowsError(try other.deactivate())
        XCTAssertThrowsError(try active.consume(item.id))
        XCTAssertEqual(try active.next(), item)
        try manager.removeItem(at: damaged)
        let receipt = try active.consume(item.id)
        XCTAssertEqual(receipt, item)
        XCTAssertThrowsError(try active.consume(item.id))
        XCTAssertNil(try active.next())
        XCTAssertThrowsError(try other.retry(receipt))
        try active.retry(receipt)
        XCTAssertThrowsError(try active.retry(receipt))
        XCTAssertEqual(try active.next(), item)

        // Re-sealing an identical item must still require a new confirmation.
        try manager.removeItem(at: file)
        try XauShareInbox.save(item, to: XauShareInbox.destination(in: root))
        XCTAssertThrowsError(try active.consume(item.id))
        XCTAssertEqual(try active.next(), item)
        _ = try active.consume(item.id)
        active.finish(item.id)
        XCTAssertThrowsError(try active.retry(item))
        XCTAssertNil(try active.next())
        try active.deactivate()
        XCTAssertThrowsError(try XauShareInbox.destination(in: root))
        XCTAssertThrowsError(try active.next())
    }
}
