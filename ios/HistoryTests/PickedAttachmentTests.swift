import Foundation
import ImageIO
import UIKit
import XCTest
@testable import XauXatNext

final class PickedAttachmentTests: XCTestCase {
    func testGIFOpeningUsesTheBoundedImageReader() throws {
        let gif = try XCTUnwrap(Data(base64Encoded: "R0lGODlhAQABAIAAAAAAAP///ywAAAAAAQABAAACAkQBADs="))
        let frame = try XCTUnwrap(XauAttachmentImage.decode(gif, pixels: 480))
        XCTAssertEqual(frame.width, 1)
        XCTAssertEqual(frame.height, 1)
        XCTAssertNil(XauAttachmentImage.decode(Data("GIF89a".utf8), pixels: 480))
    }

    func testDocumentPreservesBinaryBytesAndRejectsEmptyOrOversizeInput() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bin")
        defer { try? FileManager.default.removeItem(at: url) }
        let bytes = Data([0, 0xFE, 0xFF, 0, 0x55])
        try bytes.write(to: url)
        let picked = try XauPickedAttachment.document(at: url)
        XCTAssertEqual(picked.name, url.lastPathComponent)
        XCTAssertEqual(picked.kind, "file")
        XCTAssertEqual(picked.data, bytes)
        XCTAssertNil(picked.preview)
        try Data().write(to: url)
        XCTAssertThrowsError(try XauPickedAttachment.document(at: url)) {
            XCTAssertEqual($0 as? XauPickedAttachment.Failure, .empty)
        }
        try Data(repeating: 3, count: XauPickedAttachment.maxBytes + 1).write(to: url)
        XCTAssertThrowsError(try XauPickedAttachment.document(at: url)) {
            XCTAssertEqual($0 as? XauPickedAttachment.Failure, .tooLarge)
        }
        let remote = try XCTUnwrap(URL(string: "https://example.invalid/photo.jpg"))
        XCTAssertThrowsError(try XauPickedAttachment.document(at: remote))
    }

    @MainActor
    func testPhotographKeepsAspectAndProducesBoundedJPEGAndPreview() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let size = CGSize(width: 2048, height: 1024)
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            for col in 0..<512 {
                UIColor(hue: CGFloat(col % 9) / 9, saturation: 0.9, brightness: 0.7, alpha: 1).setFill()
                context.fill(CGRect(x: col * 4, y: 0, width: 4, height: 1024))
            }
        }
        let picked = try XCTUnwrap(XauPickedAttachment.photo(image))
        XCTAssertEqual(picked.kind, "image")
        XCTAssertTrue(picked.name.hasSuffix(".jpg"))
        XCTAssertLessThanOrEqual(picked.data.count, XauPickedAttachment.maxBytes)
        let preview = try XCTUnwrap(picked.preview)
        let prefix = "data:image/jpg;base64,"
        XCTAssertTrue(preview.hasPrefix(prefix))
        let thumb = try XCTUnwrap(Data(base64Encoded: String(preview.dropFirst(prefix.count))))
        XCTAssertLessThanOrEqual(thumb.count, 6144)
        for bytes in [picked.data, thumb] {
            XCTAssertTrue(bytes.starts(with: [0xFF, 0xD8]))
            let frame = try XCTUnwrap(UIImage(data: bytes)?.cgImage)
            XCTAssertLessThanOrEqual(frame.width, 1536)
            XCTAssertEqual(frame.width, frame.height * 2)
            let source = try XCTUnwrap(CGImageSourceCreateWithData(bytes as CFData, nil))
            let info = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
            XCTAssertNil(info[kCGImagePropertyGPSDictionary])
            XCTAssertNil(info[kCGImagePropertyExifDictionary])
        }
    }
}
