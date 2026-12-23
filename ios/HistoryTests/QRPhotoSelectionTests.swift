import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import XauXatNext

final class QRPhotoSelectionTests: XCTestCase {
    @MainActor
    func testVerificationImageCannotBeImportedAsAnInvitation() async throws {
        let code = String(repeating: "12345 ", count: 15) + "678"
        let image = try XCTUnwrap(XauInviteQR.render(code))
        XCTAssertThrowsError(try XauInviteQR.read(image))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        try XCTUnwrap(UIImage(cgImage: image).pngData()).write(to: url)
        let provider = NSItemProvider()
        provider.registerFileRepresentation(forTypeIdentifier: UTType.png.identifier,
                                            fileOptions: [], visibility: .all) { completion in
            DispatchQueue.global().async { completion(url, false, nil) }
            return nil
        }
        let loaded = expectation(description: "Verification read once")
        loaded.assertForOverFulfill = true
        let expected = code.replacingOccurrences(of: " ", with: "")
        let progress = XauInviteReader.load(provider, for: .verification) { result in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(result, .success(expected))
            loaded.fulfill()
        }
        await fulfillment(of: [loaded], timeout: 20)
        withExtendedLifetime(progress) {}
    }

    // Use the original test sender and a real file provider. No library
    // permission, network access or synthetic selection in the app.
    @MainActor
    func testImportSignedLegacyQRFromImageProvider() async throws {
        let link = "https://smp8.invalid/i#AAECAwQFBgcICQoLDA0ODxAREhMUFRYX/AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8"
        let signed = try XCTUnwrap(xauXatSignedContactInviteLink(links: [link], expiresAt: nil))
        let image = try XCTUnwrap(XauInviteQR.render(signed))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        defer { try? FileManager.default.removeItem(at: url) }
        try XCTUnwrap(UIImage(cgImage: image).pngData()).write(to: url)

        var photo = XauQRPhotoSelection()
        let ticket = try XCTUnwrap(photo.begin())
        let provider = NSItemProvider()
        provider.registerFileRepresentation(forTypeIdentifier: UTType.png.identifier,
                                            fileOptions: [], visibility: .all) { completion in
            DispatchQueue.global().async { completion(url, false, nil) }
            return nil
        }
        photo.pick(provider, for: ticket)
        XCTAssertNil(photo.takeProvider())
        photo.dismissed()
        let selected = try XCTUnwrap(photo.takeProvider())
        let loaded = expectation(description: "Signed invite decoded on iOS")
        loaded.assertForOverFulfill = true
        let progress = XauInviteReader.load(selected) { result in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(result, .success(signed))
            XCTAssertEqual(try? XauLegacyInvite.unwrap(result.get()), link)
            loaded.fulfill()
        }
        await fulfillment(of: [loaded], timeout: 20)
        withExtendedLifetime(progress) {}
        XCTAssertNil(photo.takeProvider())
    }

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
