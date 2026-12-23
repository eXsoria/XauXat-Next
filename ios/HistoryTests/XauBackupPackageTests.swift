import XCTest
@testable import XauXatNext

final class XauBackupPackageTests: XCTestCase {
    private func sample(file: String? = "abc/current") -> XauBackupPackage {
        let credential = XauBackupPackage.Credential(service: .paired, account: "abc",
                                                     data: Data(repeating: 1, count: 32), marker: Data([1]))
        let files = file.map { [XauBackupPackage.File(area: .paired, path: $0, data: Data([2]))] } ?? []
        return XauBackupPackage(id: UUID(), owners: [UUID()], profile: Data([3]),
                                credentials: [credential], files: files)
    }

    func testInventoryRequiresCommittedHistoryAndRejectsIncompleteData() throws {
        let valid = sample()
        let data = try valid.encoded()
        XCTAssertEqual(try XauBackupPackage.read(data), valid)
        XCTAssertThrowsError(try XauBackupPackage.read(data.dropLast()))
        XCTAssertThrowsError(try sample(file: nil).encoded())
        XCTAssertThrowsError(try sample(file: "../abc/current").encoded())
        XCTAssertFalse(XauBackupPackage.safePath("/tmp/current"))
        XCTAssertFalse(XauBackupPackage.safePath("sub//current"))
        XCTAssertFalse(XauBackupPackage.safePath("sub\\current"))
        let tooMany = Array(repeating: valid.files[0], count: XauBackupPackage.maxCount)
        let oversized = XauBackupPackage(id: valid.id, owners: valid.owners, profile: valid.profile,
                                         credentials: valid.credentials, files: tooMany)
        XCTAssertThrowsError(try oversized.validate())
    }

    #if canImport(CryptoKit)
    func testWrongTransferCodeAndDamagedArchiveNeverReturnAPartialInventory() throws {
        let code = UUID()
        let payload = sample()
        let bytes = try XauBackupSeal.seal(payload, code: code)
        XCTAssertEqual(try XauBackupSeal.open(bytes, code: code), payload)
        XCTAssertThrowsError(try XauBackupSeal.open(bytes, code: UUID()))
        XCTAssertThrowsError(try XauBackupSeal.open(bytes.dropLast(), code: code))
        var changed = bytes
        changed[changed.count / 2] ^= 1
        XCTAssertThrowsError(try XauBackupSeal.open(changed, code: code))
    }
    #endif
}
