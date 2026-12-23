import XCTest
@testable import XauXatNext

final class XauChatShapeTests: XCTestCase {
    func testShapesRespectShortBubblesAndOriginalAvatarScale() {
        let compact = CGSize(width: 20, height: 16)
        let short = XauChatShape.Bubble(size: compact, roundness: 3, tail: true)
        XCTAssertEqual(short.radiusX, 10)
        XCTAssertEqual(short.radiusY, 8)
        XCTAssertEqual(short.tailHeight, 8)
        let square = XauChatShape.Bubble(size: compact, roundness: -1, tail: false)
        XCTAssertEqual(square.radiusX, 0)
        XCTAssertEqual(square.tailWidth, 0)
        XCTAssertEqual(square.control, 0)
        let photo = XauChatShape.Portrait(size: 100, percent: 0)
        XCTAssertEqual(photo.edge, 93.5, accuracy: 0.0001)
        XCTAssertEqual(photo.radius, 0)
        let circle = XauChatShape.Portrait(size: 50, percent: 80)
        XCTAssertEqual(circle.radius, 25, accuracy: 0.0001)
        XCTAssertTrue(circle.circular)
        XCTAssertEqual(XauChatShape.photo(.infinity), 22.5)
        XCTAssertEqual(XauChatShape.roundness(.nan), 0.75)
    }
}
