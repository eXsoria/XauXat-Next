import XCTest
@testable import XauXatNext

final class ContactRetentionTests: XCTestCase {
    func testConfirmationBindsTheSelectedHistoryAndUsesALocalCommand() throws {
        func read(_ choice: String = "default", seed: UInt8 = 3, at: String = "null") throws -> ContactRetention {
            let token = Data(repeating: seed, count: 32).base64EncodedString()
            let json = #"{"choice":"\#(choice)","expected":"\#(token)","next_at":\#(at)}"#
            return try JSONDecoder().decode(ContactRetention.self, from: Data(json.utf8))
        }
        let current = try read()
        XCTAssertFalse(current.choice.deletes)
        XCTAssertNil(current.next)
        XCTAssertEqual(try current.command(.quarter, current: read()), [
            "op": "local_retention", "choice": "900",
            "expected": Data(repeating: 3, count: 32).base64EncodedString()
        ])
        XCTAssertThrowsError(try current.command(.quarter, current: read(seed: 4)))
        XCTAssertThrowsError(try current.command(.quarter, current: nil))
        XCTAssertThrowsError(try current.command(.inherited, current: current))
        XCTAssertThrowsError(try read("never", at: "1200"))
        XCTAssertThrowsError(try read("60"))
        XCTAssertEqual(try read("18000", at: "18100").next?.timeIntervalSince1970, 18100)
        XCTAssertEqual(ContactRetention.Choice.allCases.filter(\.deletes).count, 8)
    }
}
