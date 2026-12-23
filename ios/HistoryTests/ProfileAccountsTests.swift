import XCTest
@testable import XauXatNext

final class ProfileAccountsTests: XCTestCase {
    func testTransferredReceiptSurvivesPrimaryAndAlternatePINReservations() throws {
        let clock = PINClock(wall: Date(timeIntervalSince1970: 1_000), elapsed: 200)
        func account(_ n: UInt8) -> ProfilePINStorage {
            let lock = ProfilePINRecord(salt: Data(repeating: n, count: 16), sealed: Data([n]))
            return ProfilePINStorage(lock: lock, rotated: true, identities: true)
        }
        let main = account(1), other = account(2)
        var stored = ProfileAccounts(primary: main, alternate: other)
        let receipt = XauBackupReceipt(id: UUID(), digest: Data(repeating: 3, count: 32))
        stored.transfer = receipt
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        var bytes = try encoder.encode(stored)
        XCTAssertThrowsError(try decoder.decode(ProfilePINStorage.self, from: bytes))
        for scope in [ProfileAccounts.Scope.alternate, .primary] {
            var before = try decoder.decode(ProfileAccounts.self, from: bytes)
            XCTAssertEqual(before.candidates(for: nil), [.primary, .alternate])
            var pending = before
            XCTAssertEqual(pending.reserve(at: clock, for: nil), .retry(2))
            XCTAssertEqual(try decoder.decode(ProfileAccounts.self, from: encoder.encode(pending)).transfer, receipt)
            before.succeeded(scope)
            bytes = try encoder.encode(before)
            XCTAssertEqual(try decoder.decode(ProfileAccounts.self, from: bytes), stored)
        }
        stored.paused = true
        XCTAssertThrowsError(try decoder.decode(ProfileAccounts.self, from: encoder.encode(stored)))
        stored.paused = false
        stored.transfer = XauBackupReceipt(id: receipt.id, digest: Data())
        XCTAssertThrowsError(try decoder.decode(ProfileAccounts.self, from: encoder.encode(stored)))
    }

    func testPausedProfileNeedsExplicitOwnerManagement() throws {
        let clock = PINClock(wall: Date(timeIntervalSince1970: 1_000), elapsed: 200)
        func account(_ n: UInt8) -> ProfilePINStorage {
            let lock = ProfilePINRecord(salt: Data(repeating: n, count: 16), sealed: Data([n]))
            return ProfilePINStorage(lock: lock, rotated: n == 1)
        }
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let main = account(1), other = account(2)
        var stored = ProfileAccounts(primary: main, alternate: other)
        XCTAssertEqual(stored.candidates(for: nil), [.primary, .alternate])
        stored.paused = true
        let encoded = try encoder.encode(stored)
        XCTAssertThrowsError(try decoder.decode(ProfilePINStorage.self, from: encoded))
        stored = try decoder.decode(ProfileAccounts.self, from: encoded)
        XCTAssertTrue(stored.paired)
        XCTAssertTrue(stored.paused)
        XCTAssertEqual(stored.candidates(for: nil), [.primary])
        XCTAssertEqual(stored.candidates(for: .alternate), [.alternate])
        XCTAssertEqual(stored.reserve(at: clock, for: nil), .retry(2))
        XCTAssertEqual(stored.alternate, other)
        stored.succeeded(.primary)
        for expected in [PINStatus.retry(2), .retry(1), .waiting(3600)] {
            XCTAssertEqual(stored.reserve(at: clock, for: .alternate), expected)
            stored = try decoder.decode(ProfileAccounts.self, from: encoder.encode(stored))
            XCTAssertEqual(stored.status(at: clock, for: nil).0, .ready)
            XCTAssertEqual(stored.primary, main)
        }
        XCTAssertNil(stored.reserve(at: clock, for: .alternate))
        let later = PINClock(wall: clock.wall.addingTimeInterval(3600), elapsed: clock.elapsed + 3600)
        XCTAssertEqual(stored.status(at: later, for: .alternate).0, .ready)
        stored.paused = false
        let resumed = try decoder.decode(ProfileAccounts.self, from: encoder.encode(stored))
        XCTAssertEqual(resumed, ProfileAccounts(primary: main, alternate: other))
        XCTAssertEqual(resumed.candidates(for: nil), [.primary, .alternate])
    }

    func testAlternatePreservesOriginalRecordAndNeverRefillsPrimaryAttempts() throws {
        let clock = PINClock(wall: Date(timeIntervalSince1970: 1_000), elapsed: 200)
        func account(_ n: UInt8) -> ProfilePINStorage {
            let lock = ProfilePINRecord(salt: Data(repeating: n, count: 16), sealed: Data([n]))
            return ProfilePINStorage(lock: lock, rotated: n == 1)
        }
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        let main = account(1), other = account(2)
        for item in [main, other] {
            let original = try decoder.decode(ProfileAccounts.self, from: encoder.encode(item))
            XCTAssertFalse(original.paired)
            XCTAssertEqual(try decoder.decode(ProfilePINStorage.self, from: encoder.encode(original)), item)
        }
        var stored = ProfileAccounts(primary: main, alternate: other)
        XCTAssertFalse(ProfileAccounts(primary: main, alternate: main).valid)
        XCTAssertThrowsError(try decoder.decode(ProfilePINStorage.self, from: encoder.encode(stored)))
        XCTAssertEqual(stored.reserve(at: clock, for: .alternate), .retry(2))
        XCTAssertEqual(stored.primary, main)
        stored.succeeded(.alternate)
        XCTAssertEqual(stored.alternate, other)
        for status in [PINStatus.retry(2), .retry(1), .waiting(3600)] {
            XCTAssertEqual(stored.reserve(at: clock, for: nil), status)
            stored = try decoder.decode(ProfileAccounts.self, from: encoder.encode(stored))
            stored.succeeded(.alternate)
            XCTAssertEqual(stored.status(at: clock, for: nil).0, status)
            XCTAssertEqual(stored.alternate, other)
        }
        XCTAssertNil(stored.reserve(at: clock, for: nil))
        let later = PINClock(wall: clock.wall.addingTimeInterval(3600), elapsed: clock.elapsed + 3600)
        XCTAssertEqual(stored.status(at: later, for: nil).0, .ready)
        XCTAssertEqual(stored.primary, main)
    }
}
