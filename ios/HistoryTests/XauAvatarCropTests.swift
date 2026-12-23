import XCTest
@testable import XauXatNext

final class XauAvatarCropTests: XCTestCase {
    func testCropKeepsTheChosenSquareThroughRotationAndZoom() {
        let photo = CGSize(width: 1200, height: 900)
        var crop = XauAvatarCrop()
        XCTAssertEqual(crop.pixels(in: photo), CGRect(x: 150, y: 0, width: 900, height: 900))
        crop.magnify(to: 2, image: photo)
        crop.pan(to: CGSize(width: -0.5, height: 0.1), image: photo)
        let chosen = CGRect(x: 600, y: 180, width: 450, height: 450)
        for screen in [CGSize(width: 390, height: 660), CGSize(width: 700, height: 220)] {
            let diameter = XauAvatarCrop.diameter(in: screen)
            XCTAssertLessThanOrEqual(diameter, min(screen.height, 300))
            XCTAssertEqual(crop.display(photo, diameter: diameter).height, 2 * diameter, accuracy: 0.001)
            XCTAssertEqual(crop.pixels(in: photo), chosen)
        }
        let portrait = CGSize(width: 901, height: 1217)
        crop.magnify(to: 8, image: portrait)
        crop.pan(to: CGSize(width: 100, height: -100), image: portrait)
        XCTAssertEqual(crop.pixels(in: portrait), CGRect(x: 0, y: 1037, width: 180, height: 180))
        crop.magnify(to: 0, image: portrait)
        XCTAssertEqual(crop.pixels(in: portrait), CGRect(x: 0, y: 316, width: 901, height: 901))
    }
}
