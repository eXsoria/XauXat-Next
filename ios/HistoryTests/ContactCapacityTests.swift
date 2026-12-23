import XCTest
@testable import XauXatNext

final class ContactCapacityTests: XCTestCase {
    func testAllocationExtendsTheFirstEightAndRespectsHiddenHoles() {
        XCTAssertEqual(XauContactSlots.count, 64)
        XCTAssertEqual(ProfileDelivery.limit, XauContactSlots.count)
        var occupied = Set(1...8)
        for expected in 8..<64 {
            XCTAssertEqual(XauContactSlots.nextPosition(occupied: occupied, archived: []), expected)
            occupied.insert(expected + 1)
        }
        XCTAssertNil(XauContactSlots.nextPosition(occupied: occupied, archived: []))
        occupied.remove(4)
        XCTAssertNil(XauContactSlots.nextPosition(occupied: occupied, archived: [4]))
        occupied.remove(64)
        XCTAssertEqual(XauContactSlots.nextPosition(occupied: occupied, archived: [4]), 63)
        XCTAssertEqual(XauContactSlots.nextPosition(occupied: occupied, archived: []), 3)
    }
}
