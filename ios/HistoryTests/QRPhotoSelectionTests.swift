import XCTest
@testable import XauXatNext

final class QRPhotoSelectionTests: XCTestCase {
    func testOneSelectionDeliveredOnceAfterDismissal() throws {
        var photo = XauQRPhotoSelection()
        let ticket = try XCTUnwrap(photo.begin())
        XCTAssertNil(photo.begin())
        let provider = NSItemProvider()
        photo.pick(provider, for: ticket)
        photo.pick(nil, for: ticket)
        XCTAssertNil(photo.picker)
        XCTAssertTrue(photo.pending)
        XCTAssertNil(photo.takeProvider())
        photo.dismissed()
        // A covering sheet may disappear before the reader is active again.
        XCTAssertTrue(photo.pending)
        XCTAssertNil(photo.begin())
        XCTAssertTrue(photo.takeProvider() === provider)
        XCTAssertNil(photo.takeProvider())
        XCTAssertFalse(photo.pending)
    }

    func testSwipeAndCancelDoNotLetLateCallbacksCloseTheNextPicker() throws {
        var photo = XauQRPhotoSelection()
        let old = try XCTUnwrap(photo.begin())
        photo.picker = nil
        photo.pick(NSItemProvider(), for: old)
        photo.dismissed()
        XCTAssertFalse(photo.pending)
        let current = try XCTUnwrap(photo.begin())
        photo.pick(NSItemProvider(), for: old)
        photo.dismissed()
        XCTAssertEqual(photo.picker?.id, current)
        XCTAssertTrue(photo.pending)
        photo.pick(nil, for: current)
        photo.dismissed()
        XCTAssertNil(photo.takeProvider())
        XCTAssertFalse(photo.pending)
    }

    func testBackgroundInvalidatesProviderBeforeDismissal() throws {
        var photo = XauQRPhotoSelection()
        let ticket = try XCTUnwrap(photo.begin())
        photo.pick(NSItemProvider(), for: ticket)
        photo = XauQRPhotoSelection()
        photo.pick(NSItemProvider(), for: ticket)
        photo.dismissed()
        XCTAssertNil(photo.takeProvider())
        XCTAssertFalse(photo.pending)
    }

    func testTemporaryInactivityDefersDeliveryButBackgroundDiscardsIt() throws {
        var photo = XauQRPhotoSelection()
        photo.decoded = .success("https://example.invalid/i")
        XCTAssertNil(photo.takeResult(whenActive: false))
        XCTAssertNil(photo.begin())
        let value = try XCTUnwrap(photo.takeResult(whenActive: true))
        XCTAssertEqual(try value.get(), "https://example.invalid/i")
        XCTAssertNil(photo.takeResult(whenActive: true))
        photo.decoded = .failure(.noCode)
        photo = XauQRPhotoSelection()
        XCTAssertNil(photo.takeResult(whenActive: true))
    }
}
