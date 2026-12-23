import XCTest
@testable import XauXatNext

final class ContactReceiptsTests: XCTestCase {
    func testOnlyTheCurrentDeliveryPreferenceIsChanged() throws {
        let saved = try JSONDecoder().decode(ContactReceipts.self, from: Data(#"{"choice":"default","enabled":true}"#.utf8))
        let disabled = ContactReceipts(choice: .no, enabled: false)
        XCTAssertEqual(try saved.request(.no, current: saved),
                       ["op": "delivery_receipts", "choice": "no", "expected": "default"])
        XCTAssertEqual(try disabled.request(.inherited, current: disabled)["expected"], "no")
        XCTAssertThrowsError(try saved.request(.yes, current: nil))
        XCTAssertThrowsError(try saved.request(.yes, current: disabled))
        XCTAssertThrowsError(try saved.request(.inherited, current: saved))
    }
}
