import XCTest
@testable import XauXatNext

final class ContactCapacityTests: XCTestCase {
    func testAllocationExtendsTheFirstEightAndRespectsHiddenHoles() {
        XCTAssertEqual(XauContactSlots.count, 100)
        XCTAssertEqual(ProfileDelivery.limit, XauContactSlots.count)
        var occupied = Set(1...8)
        for expected in 8..<100 {
            XCTAssertEqual(XauContactSlots.nextPosition(occupied: occupied, archived: []), expected)
            occupied.insert(expected + 1)
        }
        XCTAssertNil(XauContactSlots.nextPosition(occupied: occupied, archived: []))
        occupied.remove(4)
        XCTAssertNil(XauContactSlots.nextPosition(occupied: occupied, archived: [4]))
        occupied.remove(100)
        XCTAssertEqual(XauContactSlots.nextPosition(occupied: occupied, archived: [4]), 99)
        XCTAssertEqual(XauContactSlots.nextPosition(occupied: occupied, archived: []), 3)
    }
}
