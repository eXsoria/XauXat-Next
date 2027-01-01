import UIKit
import XCTest
@testable import XauXatNext

final class ConversationScrollTests: XCTestCase {
    func testReversalPreservesDirectionAndRenameAndKeepsRowsBeyondFormerBatch() {
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        let rows = (0..<120).map { index in
            XauHistory.Message(id: Data(repeating: UInt8(index / 2), count: 16),
                               text: "sample", state: index.isMultiple(of: 2) ? .received : .delivered,
                               createdAt: day)
        }
        let change = ContactNameChange(id: rows[0].id, fromName: "A", toName: "B",
                                       createdAt: day, afterRows: 10)
        let entries = ConversationEntry.ordered(rows, changes: [change])
        let items = XauDirectTimelineItem.newestFirst(entries, unread: 2, showDates: true)
        XCTAssertEqual(items.count, 121)
        XCTAssertEqual(Set(items.map(\.id)).count, 121)
        XCTAssertEqual(items.first?.id, .text(rows[119].rowID))
        XCTAssertEqual(items.last?.id, .text(rows[0].rowID))
        XCTAssertEqual(items[110].id, .rename(change.id))
        XCTAssertEqual(items.compactMap(\.day), [day])
        XCTAssertEqual(items.filter(\.unread).map(\.id), [.text(rows[118].rowID), .text(rows[116].rowID)])
    }

    func testFiltersExcludeDeletedAndTimedMessages() throws {
        var row = XauHistory.Message(id: Data(repeating: 3, count: 16),
                                     text: "https://example.org", state: .received)
        XCTAssertTrue(XauDirectContentFilter.links.matches(row))
        row.markedDeleted = true
        XCTAssertFalse(XauDirectContentFilter.links.matches(row))
        row.markedDeleted = false
        row.text = "#https://example.org#"
        XCTAssertFalse(XauDirectContentFilter.links.matches(row))
        row.text = "https://example.org"
        row.timed = try JSONDecoder().decode(ConversationTimed.self, from: Data(
            #"{"ttl":121,"expires_at":null}"#.utf8))
        XCTAssertFalse(XauDirectContentFilter.links.matches(row))
    }

    @MainActor func testQuotedFormattingNeverCarriesSecretsOrInteractiveLinks() {
        let quoted = XauMessageLinks.quotedText("*texto* #oculto# https://example.org #incompleto")
        XCTAssertEqual(String(quoted.characters), "texto •••••• https://example.org ••••••")
        XCTAssertTrue(quoted.runs.allSatisfy { $0.link == nil })
    }

    @MainActor func testDragSynchronisesComposerFocusOnlyWhileAttached() {
        let scroll = EndlessScrollView<XauDirectTimelineItem>(frame: .zero)
        var dismissals = 0
        scroll.onBeginDragging = { dismissals += 1 }
        XCTAssertEqual(scroll.keyboardDismissMode, .onDrag)
        scroll.scrollViewWillBeginDragging(scroll)
        XCTAssertEqual(dismissals, 1)
        scroll.detach()
        scroll.scrollViewWillBeginDragging(scroll)
        XCTAssertEqual(dismissals, 1)
    }

    @MainActor func testScrollingAcrossManyCellsAndDetachingClearsAllIdentifiers() {
        let host = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 640))
        let scroll = EndlessScrollView<XauDirectTimelineItem>(frame: host.bounds)
        scroll.createCell = { _, _, pool in
            pool.popLast() ?? UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 50))
        }
        host.addSubview(scroll)
        let items = (0..<125).map {
            XauDirectTimelineItem(id: .rename(Data([UInt8($0)])), date: nil, day: nil,
                                  closes: true, timed: false, unread: false)
        }
        scroll.updateItems(items)
        scroll.scrollToItem(80)
        scroll.setNeedsLayout()
        scroll.layoutIfNeeded()
        XCTAssertTrue(scroll.listState.visibleItems.contains { $0.item.id == items[80].id })
        XCTAssertLessThan(scroll.listState.visibleItems.count, items.count)
        scroll.scrollToBottom()
        XCTAssertEqual(scroll.listState.firstVisibleItemId, items[0].id)
        scroll.detach()
        XCTAssertTrue(scroll.listState.items.isEmpty)
        XCTAssertTrue(scroll.listState.visibleItems.isEmpty)
        XCTAssertTrue(scroll.cellsToReuse.isEmpty)
        XCTAssertNil(scroll.listState.firstVisibleItemId)
        XCTAssertNil(scroll.scrollBarView.superview)
    }
}
