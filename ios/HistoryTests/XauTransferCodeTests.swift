import XCTest
@testable import XauXatNext

final class XauTransferCodeTests: XCTestCase {
    func testTransferAndInvitationReadersAreDisjoint() throws {
        let value = String(repeating: "123456AB", count: 5)
        let transfer = "XAU-NEXT-V1/" + value
        let invite = "simplex:/invitation#test"
        XCTAssertEqual(try XauInviteQR.single([transfer], for: .transfer), value)
        XCTAssertThrowsError(try XauInviteQR.single([invite], for: .transfer))
        XCTAssertThrowsError(try XauInviteQR.single([transfer, invite], for: .transfer))
        XCTAssertThrowsError(try XauInviteQR.single([String(transfer.dropLast())], for: .transfer))
        XCTAssertThrowsError(try XauInviteQR.single([transfer]))
        XCTAssertThrowsError(try XauInviteQR.single([transfer], for: .verification))
    }

    #if canImport(CryptoKit)
    func testManualEntryAndQRUseTheSameDestinationAndDetectTypos() throws {
        let code = XauTransferCode(UUID())
        let raw = try XauInviteQR.single([code.symbol], for: .transfer)
        XCTAssertEqual(XauTransferCode(raw)?.code, code.code)
        XCTAssertEqual(XauTransferCode(code.lines.lowercased())?.code, code.code)
        XCTAssertNil(XauTransferCode(String(raw.dropLast()) + (raw.last == "0" ? "1" : "0")))
        XCTAssertNil(XauTransferCode(code.code.uuidString))
    }
    #endif

    // An install that already made a code may be the only place the account
    // can still land: the old iPhone is deactivated before the copy arrives.
    @MainActor func testAnInstallThatAlreadyMadeACodeCanStillFinish() {
        XCTAssertFalse(XauProfile.resumesTransfer(pending: false, enrolled: false, declined: false), "nothing starts one")
        XCTAssertTrue(XauProfile.resumesTransfer(pending: false, enrolled: true, declined: false))
        XCTAssertFalse(XauProfile.resumesTransfer(pending: false, enrolled: true, declined: true), "the user went back")
        XCTAssertTrue(XauProfile.resumesTransfer(pending: true, enrolled: true, declined: true), "a stored copy cannot be skipped")
    }
}
