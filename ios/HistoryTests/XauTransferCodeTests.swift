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
}
