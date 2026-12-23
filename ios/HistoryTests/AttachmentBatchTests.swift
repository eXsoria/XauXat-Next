import Foundation
import XCTest
@testable import XauXatNext

final class AttachmentBatchTests: XCTestCase {
    func testOrderedSelectionHasNoPartialResultAndEnforcesBothLimits() throws {
        let media = ["video", "image", "file"].map {
            XauPickedAttachment(name: $0, kind: $0, data: Data([1]), preview: nil)
        }
        var selection = try XCTUnwrap(XauAttachmentBatch(count: 3))
        for item in media {
            XCTAssertNil(selection.result)
            XCTAssertTrue(selection.append(item))
        }
        XCTAssertEqual(selection.result?.map(\.kind), ["video", "image", "file"])
        XCTAssertTrue(XauAttachmentBatch.accepts(Array(repeating: media[0], count: 10)))
        XCTAssertFalse(XauAttachmentBatch.accepts(Array(repeating: media[0], count: 11)))
        XCTAssertFalse(XauAttachmentBatch.accepts([]))

        let eight = XauPickedAttachment(name: "a", kind: "file", data: Data(repeating: 1, count: 8 * 1024 * 1024),
                                        preview: nil)
        XCTAssertTrue(XauAttachmentBatch.accepts([eight, eight, eight]))
        var overflow = try XCTUnwrap(XauAttachmentBatch(count: 4))
        for _ in 0..<3 { XCTAssertTrue(overflow.append(eight)) }
        XCTAssertFalse(overflow.append(media[0]))
        XCTAssertNil(overflow.result)
        XCTAssertEqual(overflow.count, 0)
        XCTAssertFalse(overflow.append(media[1]))
        let empty = XauPickedAttachment(name: "a", kind: "file", data: Data(), preview: nil)
        XCTAssertFalse(XauAttachmentBatch.accepts([media[0], empty]))
        let large = XauPickedAttachment(name: "b", kind: "file", data: eight.data + Data([1]), preview: nil)
        XCTAssertFalse(XauAttachmentBatch.accepts([large]))
    }
}
