import SwiftUI
import UIKit
import XCTest
@testable import XauXatNext

final class ContactPhotoTests: XCTestCase {
    private func snapshot(_ image: Any? = nil, phase: String = "active",
                          previous: PairedSnapshot? = nil) throws -> PairedSnapshot {
        let row: [String: Any] = [
            "id": Data(repeating: 1, count: 16).base64EncodedString(),
            "state": 0, "text": "Olá"
        ]
        var wire: [String: Any] = [
            "name": "Pessoa", "phase": phase, "link": "",
            "rows": phase == "active" ? [row] : []
        ]
        wire["image"] = image
        return try PairedSnapshot(data: JSONSerialization.data(withJSONObject: wire), reusing: previous?.photo)
    }

    @MainActor
    private func fixture(_ color: UIColor, type: String = "png", width: Int = 24) throws -> String {
        let size = CGSize(width: width, height: 24)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        let data = try XCTUnwrap(type == "png" ? image.pngData() : image.jpegData(compressionQuality: 0.85))
        let value = "data:image/\(type);base64," + data.base64EncodedString()
        XCTAssertLessThanOrEqual(value.utf8.count, 12_500)
        return value
    }

    @MainActor
    func testPrivateAddressReplyShowsItsPhotoAndKeepsTheOriginalChoice() throws {
        var wire: [String: Any] = [
            "phase": "consent", "name": "Pessoa", "image": try fixture(.red),
            "contact_request": true, "profile_private": true, "confirmation_pending": false,
            "link": "", "rows": []
        ]
        let reply = try PairedSnapshot(data: JSONSerialization.data(withJSONObject: wire))
        XCTAssertTrue(reply.contactRequest && reply.profilePrivate)
        XCTAssertFalse(reply.acceptsAccountProfile)
        XCTAssertNotNil(reply.photo?.thumbnail)
        wire["phase"] = "active"
        XCTAssertThrowsError(try PairedSnapshot(data: JSONSerialization.data(withJSONObject: wire)))
        wire["phase"] = "consent"
        wire["contact_request"] = nil
        XCTAssertThrowsError(try PairedSnapshot(data: JSONSerialization.data(withJSONObject: wire)))
    }

    @MainActor
    func testReadsBothLegacyFormatsOnlyForActiveContacts() throws {
        for type in ["png", "jpg", "jpeg"] {
            let value = try fixture(.red, type: type)
            let image = try XCTUnwrap(snapshot(value).photo?.thumbnail)
            XCTAssertEqual(image.width, 24)
            XCTAssertEqual(image.height, 24)
            XCTAssertNil(try snapshot(value, phase: "consent").photo)
        }
        let large = try fixture(.red, width: 1200)
        let reduced = try XCTUnwrap(snapshot(large).photo?.thumbnail)
        XCTAssertLessThanOrEqual(reduced.width, 576)
    }

    @MainActor
    func testMissingRemovedOrInvalidImageDoesNotBreakHistoryOrReuseTheOldPhoto() throws {
        let png = try fixture(.red)
        let previous = try snapshot(png)
        XCTAssertNotNil(previous.photo?.thumbnail)
        let invalid: [Any?] = [
            nil, NSNull(), 42, ["url": png], "", "https://example.invalid/avatar.png",
            "data:image/gif;base64,AAAA", "data:image/png;base64,??", "data:image/jpg;base64,/9j/2Q==",
            String(png.dropLast(9)), png.replacingOccurrences(of: "png", with: "jpeg"),
            png + String(repeating: "A", count: 12_500), try fixture(.red, width: 2049)
        ]
        for value in invalid {
            let result = try snapshot(value, previous: previous)
            XCTAssertNil(result.photo?.thumbnail)
            XCTAssertEqual(result.name, "Pessoa")
            XCTAssertEqual(result.rows.map(\.text), ["Olá"])
        }
    }

    @MainActor
    func testSameNameAndHistoryObservePhotoUpdatesAndRenderEveryPlacement() throws {
        guard #available(iOS 16, *) else { throw XCTSkip("ImageRenderer requires iOS 16") }
        let red = try fixture(.red)
        let original = try snapshot(red)
        let unchanged = try snapshot(red, previous: original)
        let first = try XCTUnwrap(original.photo?.thumbnail)
        XCTAssertTrue(unchanged.photo?.thumbnail === first)
        // A second session, even with identical rows, name and image bytes,
        // has no access to the first session's last thumbnail.
        let other = try snapshot(red)
        XCTAssertFalse(other.photo?.thumbnail === first)
        let updated = try snapshot(fixture(.blue, type: "jpg"), previous: unchanged)
        XCTAssertEqual(original.name, updated.name)
        XCTAssertEqual(original.rows.map(\.rowID), updated.rows.map(\.rowID))
        let replacement = try XCTUnwrap(updated.photo?.thumbnail)
        XCTAssertFalse(first === replacement)
        for placement in XauXatAvatar.Placement.allCases {
            let view = XauXatAvatar(placement: placement, image: replacement)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 1
            let rendered = try XCTUnwrap(renderer.cgImage)
            XCTAssertEqual(rendered.width, Int(placement.size))
            XCTAssertEqual(rendered.height, Int(placement.size))
            let center = CGRect(x: rendered.width / 2, y: rendered.height / 2, width: 1, height: 1)
            let pixel = try XCTUnwrap(rendered.cropping(to: center))
            let context = try XCTUnwrap(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
                                                  bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                                              CGBitmapInfo.byteOrder32Big.rawValue))
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            try withExtendedLifetime(context) {
                let bytes = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
                XCTAssertLessThan(bytes[0], 32)
                XCTAssertGreaterThan(bytes[2], 220)
                XCTAssertGreaterThan(bytes[3], 240)
            }
            let attachment = XCTAttachment(image: UIImage(cgImage: rendered))
            attachment.name = "Synthetic avatar · \(placement)"
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
}
