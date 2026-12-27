import Foundation
import ImageIO
import UIKit
import XCTest
@testable import XauXatNext

final class PickedAttachmentTests: XCTestCase {
    func testLargeDirectDocumentRetriesImmutableSelectionAndExportsOnlyCompleteFiles() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".bin")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data([0x19]).write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        let size = XauPickedAttachment.maxBytes + 1
        try handle.seek(toOffset: UInt64(size - 1))
        try handle.write(contentsOf: Data([0xFF]))
        try handle.close()
        let cancelled = Progress(totalUnitCount: 1)
        cancelled.cancel()
        XCTAssertThrowsError(try XauPickedAttachment.document(at: url, largeDocuments: true, progress: cancelled))
        let picked = try XauPickedAttachment.document(at: url, largeDocuments: true)
        try Data([0x20]).write(to: url)
        let source = try XCTUnwrap(picked.largeDocument)
        XCTAssertTrue(picked.data.isEmpty)
        XCTAssertEqual(picked.byteCount, size)
        XCTAssertTrue(XauAttachmentBatch.accepts([picked]))
        XCTAssertFalse(XauAttachmentBatch.accepts(Array(repeating: picked, count: 8)))
        XCTAssertThrowsError(try ConversationAttachment.upload(picked, caption: ""))
        var metadata = ConversationAttachment(name: picked.name, kind: "file", size: UInt64(size),
                                              ready: true, cancelled: false, preview: nil)
        XCTAssertTrue(metadata.available)
        XCTAssertThrowsError(try XauDocumentExport(file: metadata) { _ in })
        let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: XauDocumentIO.maxBlock)
        defer { bytes.deallocate() }
        try source.read { input in
            XCTAssertEqual(input.transfer(bytes, count: XauDocumentIO.maxBlock + 1), -1)
            XCTAssertEqual(input.transfer(bytes, count: 1), 1)
            XCTAssertEqual(bytes[0], 0x19)
        }
        let result = try XauDocumentExport(file: metadata) { output in
            try source.read { input in
                while !input.complete {
                    let n = input.transfer(bytes, count: XauDocumentIO.maxBlock)
                    guard n > 0 else { throw PairedFailure.invalid }
                    XCTAssertEqual(output.transfer(bytes, count: Int(n)), n)
                }
                XCTAssertEqual(input.transfer(bytes, count: 1), 0)
                XCTAssertTrue(output.complete)
            }
        }
        let saved = try FileHandle(forReadingFrom: result.url)
        XCTAssertEqual(try saved.read(upToCount: 1), Data([0x19]))
        try saved.seek(toOffset: UInt64(size - 1))
        XCTAssertEqual(try saved.read(upToCount: 1), Data([0xFF]))
        try saved.close()
        result.discard()
        XCTAssertFalse(FileManager.default.fileExists(atPath: result.url.path))
        metadata.allow_save = true
        XCTAssertFalse(metadata.available)
    }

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
        // Exercise real source metadata. Neither coordinates nor the original
        // timestamp may survive in the attachment or its preview.
        let original = NSMutableData()
        let encoder = try XCTUnwrap(CGImageDestinationCreateWithData(original, "public.jpeg" as CFString, 1, nil))
        let metadata: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2020:01:02 03:04:05"],
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 38.7, kCGImagePropertyGPSLatitudeRef: "N"] as [CFString: Any]
        ]
        CGImageDestinationAddImage(encoder, try XCTUnwrap(image.cgImage), metadata as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(encoder))
        let input = try XCTUnwrap(CGImageSourceCreateWithData(original as Data as CFData, nil))
        let inputInfo = try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(input, 0, nil) as? [CFString: Any])
        XCTAssertNotNil(inputInfo[kCGImagePropertyGPSDictionary])
        let sourceExif = try XCTUnwrap(inputInfo[kCGImagePropertyExifDictionary] as? [CFString: Any])
        XCTAssertNotNil(sourceExif[kCGImagePropertyExifDateTimeOriginal])
        let tagged = try XCTUnwrap(UIImage(data: original as Data))
        let picked = try XCTUnwrap(XauPickedAttachment.photo(tagged))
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
            // Some ImageIO versions add these three properties even for
            // freshly rendered pixels. Reject every other EXIF field.
            if let value = info[kCGImagePropertyExifDictionary] {
                let exif = try XCTUnwrap(value as? [CFString: Any])
                let allowed: [CFString: Int] = [
                    kCGImagePropertyExifColorSpace: 1,
                    kCGImagePropertyExifPixelXDimension: frame.width,
                    kCGImagePropertyExifPixelYDimension: frame.height
                ]
                for (key, field) in exif {
                    let expected = try XCTUnwrap(allowed[key], "Unexpected EXIF field: \(key)")
                    XCTAssertEqual(field as? Int, expected)
                }
            }
        }
    }
}
