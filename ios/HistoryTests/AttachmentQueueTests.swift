import Foundation
import XCTest
@testable import XauXatNext

final class AttachmentQueueTests: XCTestCase {
    func testRetryPreservesSelectionAndOnlySendsRemainingItems() throws {
        let files = (1...4).map {
            XauPickedAttachment(name: "foto.jpg", kind: "image", data: Data([UInt8($0)]), preview: nil)
        }
        var queue = XauAttachmentQueue(files)
        let ids = queue.pending.map(\.id)
        XCTAssertEqual(queue.current?.id, ids[3])
        queue.setCaption("Última", for: ids[3])
        queue.select(ids[1])
        queue.setCaption("Segunda", for: ids[1])
        queue.select(ids[2])
        queue.remove(ids[2])
        queue.setCaption("Evento atrasado", for: ids[2])
        XCTAssertEqual(queue.pending.map(\.caption), ["", "Segunda", "Última"])
        XCTAssertTrue(queue.begin())
        XCTAssertFalse(queue.begin())
        XCTAssertEqual(queue.current?.id, ids[0])
        XCTAssertFalse(queue.acknowledge(ids[1]))
        // A late cancellation must still consume the committed file.
        XCTAssertTrue(queue.acknowledge(ids[0]))
        queue.stop(uncertain: false)
        XCTAssertEqual(queue.committed, 1)
        XCTAssertEqual(queue.total, 3)
        XCTAssertEqual(queue.current?.id, ids[3])
        XCTAssertEqual(queue.pending.map(\.caption), ["Segunda", "Última"])
        XCTAssertTrue(queue.begin())
        XCTAssertFalse(queue.acknowledge(ids[0]))
        XCTAssertEqual(queue.current?.id, ids[1])
        XCTAssertTrue(queue.acknowledge(ids[1]))
        queue.stop(uncertain: true)
        XCTAssertEqual(queue.committed, 2)
        XCTAssertEqual(queue.pending.map(\.id), [ids[3]])
        XCTAssertFalse(queue.begin())
    }
}
