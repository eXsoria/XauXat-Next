import XCTest
@testable import XauXatNext

final class ProfilePINTests: XCTestCase {
    private let origin = Date(timeIntervalSince1970: 1_800_000_000)
    private let salt = Data(repeating: 3, count: 16)
    private let sealed = Data(repeating: 7, count: 64)

    private func time(_ seconds: TimeInterval = 0, wallShift: TimeInterval = 0) -> PINClock {
        PINClock(wall: origin.addingTimeInterval(seconds + wallShift), elapsed: 20_000 + seconds)
    }

    private func persisted(_ record: ProfilePINRecord) throws -> ProfilePINRecord {
        let bytes = try JSONEncoder().encode(record)
        let loaded = try JSONDecoder().decode(ProfilePINRecord.self, from: bytes)
        XCTAssertTrue(loaded.valid)
        XCTAssertEqual(loaded.salt, salt)
        XCTAssertEqual(loaded.sealed, sealed)
        return loaded
    }

    private func blocked() -> ProfilePINRecord {
        var record = ProfilePINRecord(salt: salt, sealed: sealed)
        XCTAssertEqual(record.reserve(at: time()), .retry(2))
        XCTAssertEqual(record.reserve(at: time()), .retry(1))
        XCTAssertEqual(record.reserve(at: time()), .waiting(3600))
        return record
    }

    func testInterruptedThirdAttemptPersistsAndBlocksFurtherVerification() throws {
        var record = ProfilePINRecord(salt: salt, sealed: sealed)
        for expected in [PINStatus.retry(2), .retry(1), .waiting(3600)] {
            XCTAssertEqual(record.reserve(at: time()), expected)
            record = try persisted(record)
            XCTAssertEqual(record.status(at: time()), expected)
        }
        let locked = record
        XCTAssertNil(record.reserve(at: time(50)))
        XCTAssertNil(record.reserve(at: time(3599.8)))
        XCTAssertEqual(record, locked)
        XCTAssertEqual(record.status(at: time(3599.8)), .waiting(1))
        XCTAssertEqual(record.status(at: time(3600)), .ready)
        XCTAssertEqual(record.attempts, 0)
        XCTAssertNil(record.delay)
        XCTAssertEqual(record.reserve(at: time(3601)), .retry(2))
    }

    func testRotatedEnvelopeKeepsAttemptBudgetAndBindingAcrossReopen() throws {
        let binding = ProfileBiometricBinding(id: UUID(), wrapped: Data(repeating: 4, count: 60))
        let old = ProfilePINRecord(salt: salt, sealed: sealed, biometric: binding)
        let encoder = JSONEncoder(), decoder = JSONDecoder()
        var stored = try decoder.decode(ProfilePINStorage.self, from: encoder.encode(old))
        XCTAssertFalse(stored.rotated)
        XCTAssertEqual(try decoder.decode(ProfilePINRecord.self, from: encoder.encode(stored)), old)
        stored = ProfilePINStorage(lock: old, rotated: true)
        for expected in [PINStatus.retry(2), .retry(1), .waiting(3600)] {
            XCTAssertEqual(stored.lock.reserve(at: time()), expected)
            let data = try encoder.encode(stored)
            XCTAssertThrowsError(try decoder.decode(ProfilePINRecord.self, from: data))
            stored = try decoder.decode(ProfilePINStorage.self, from: data)
            XCTAssertTrue(stored.rotated)
            XCTAssertFalse(stored.lock.biometricAvailable)
        }
        XCTAssertNil(stored.lock.reserve(at: time(20)))
        XCTAssertEqual(stored.lock.status(at: time(3600)), .ready)
        XCTAssertEqual(stored.lock, old)
        XCTAssertTrue(stored.lock.biometricAvailable)
    }

    func testChangingCivilClockCannotReleaseOrExtendTheSameBootLock() throws {
        var record = try persisted(blocked())
        XCTAssertEqual(record.status(at: time(100, wallShift: -7200)), .waiting(3500))
        XCTAssertEqual(record.status(at: time(101, wallShift: 7200)), .waiting(3499))
        XCTAssertNil(record.reserve(at: time(3500, wallShift: 86_400)))
        XCTAssertEqual(record.reserve(at: time(3600, wallShift: -86_400)), .retry(2))
    }

    func testObservedRebootReanchorsOnlyOutstandingTime() throws {
        var record = try persisted(blocked())
        let boot = PINClock(wall: origin.addingTimeInterval(900), elapsed: 12)
        XCTAssertEqual(record.status(at: boot), .waiting(2700))
        record = try persisted(record)
        XCTAssertEqual(record.status(at: PINClock(wall: origin, elapsed: 2711)), .waiting(1))
        XCTAssertEqual(record.status(at: PINClock(wall: origin, elapsed: 2712)), .ready)
        var expired = try persisted(blocked())
        XCTAssertEqual(expired.status(at: PINClock(wall: origin.addingTimeInterval(4000), elapsed: 2)), .ready)
    }

    private struct Legacy: Codable {
        let salt: Data
        let sealed: Data
        let attempts: Int
        let nextAttempt: Date
    }

    private func legacy(_ attempts: Int, _ next: Date = .distantPast) throws -> ProfilePINRecord {
        let old = Legacy(salt: salt, sealed: sealed, attempts: attempts, nextAttempt: next)
        return try JSONDecoder().decode(ProfilePINRecord.self, from: JSONEncoder().encode(old))
    }

    func testLegacyProfilesPreserveAttemptsAndOnlyOutstandingDelay() throws {
        var noFailures = try persisted(legacy(0))
        XCTAssertEqual(noFailures.status(at: time()), .ready)
        var twice = try persisted(legacy(2))
        XCTAssertEqual(twice.reserve(at: time()), .waiting(3600))
        var waiting = try persisted(legacy(5, origin.addingTimeInterval(19)))
        XCTAssertNil(waiting.reserve(at: time()))
        waiting = try persisted(waiting)
        XCTAssertEqual(waiting.status(at: time(2, wallShift: 7200)), .waiting(17))
        XCTAssertEqual(waiting.reserve(at: time(19)), .retry(2))
        var expired = try persisted(legacy(12, origin.addingTimeInterval(-1)))
        XCTAssertEqual(expired.reserve(at: time()), .retry(2))
    }

    func testRejectsDamagedMetadataRatherThanResetting() throws {
        XCTAssertFalse(try legacy(-1).valid)
        XCTAssertFalse(try legacy(13).valid)
        XCTAssertFalse(try legacy(2, origin).valid)
        XCTAssertFalse(try legacy(3).valid)
        let data = try JSONEncoder().encode(blocked())
        let value = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        for (start, length) in [(-1, 120), (5, 0), (5, 3601)] {
            var bad = value
            bad["delay"] = ["start": start, "length": length]
            let bytes = try JSONSerialization.data(withJSONObject: bad)
            XCTAssertFalse(try JSONDecoder().decode(ProfilePINRecord.self, from: bytes).valid)
        }
    }

    func testChallengeTextIncludesCountdownAndRemainingAttempts() {
        XCTAssertNil(PINStatus.ready.message)
        XCTAssertEqual(PINStatus.retry(1).message, "PIN incorreto. Resta uma tentativa.")
        XCTAssertTrue(PINStatus.waiting(3600).message?.contains("60:00") == true)
        XCTAssertTrue(PINStatus.waiting(59).message?.contains("00:59") == true)
    }

    func testExistingProfilesOptOutAndBindingSurvivesPINLockWithoutBypass() throws {
        var record = try legacy(0)
        XCTAssertFalse(record.biometricAvailable)
        let binding = ProfileBiometricBinding(id: UUID(), wrapped: Data(repeating: 3, count: 60))
        record.biometric = binding
        record = try persisted(record)
        XCTAssertTrue(record.biometricAvailable)
        for expected in [PINStatus.retry(2), .retry(1), .waiting(3600)] {
            XCTAssertEqual(record.reserve(at: time()), expected)
            record = try persisted(record)
            XCTAssertFalse(record.biometricAvailable)
        }
        XCTAssertEqual(record.status(at: time(3599)), .waiting(1))
        XCTAssertFalse(record.biometricAvailable)
        XCTAssertEqual(record.status(at: time(3600)), .ready)
        XCTAssertTrue(record.biometricAvailable)
        XCTAssertEqual(record.biometric, binding)
    }
}
