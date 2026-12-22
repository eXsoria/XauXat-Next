import XCTest
@testable import XauXatNext

final class ConversationInputTests: XCTestCase {
    func testSubmitCapturesSynchronouslyAndKeepsNextDraftEvenIfIdentical() {
        var input = ConversationInput()
        input.text = "  \n"
        XCTAssertNil(input.submit())

        input.text = "Olá 👋"
        let captured = input.submit()
        XCTAssertEqual(captured, "Olá 👋")
        XCTAssertEqual(input.text, "")
        input.text = "segundo"
        XCTAssertNil(input.submit())
        XCTAssertEqual(input.text, "segundo")
        input.text = "Olá 👋"
        input.complete()
        XCTAssertEqual(input.text, "Olá 👋")
        XCTAssertTrue(input.canSubmit)
    }

    func testOnlyExplicitRejectionCanRestoreUncommittedText() {
        var input = ConversationInput()
        input.text = "anterior"
        let original = input.submit()
        input.complete(rejecting: original)
        XCTAssertEqual(input.text, "anterior")
        XCTAssertNil(input.rejected)
        _ = input.submit()
        input.text = "nova"
        input.complete(rejecting: original)
        XCTAssertEqual(input.text, "nova")
        XCTAssertEqual(input.rejected, "anterior")
        XCTAssertFalse(input.canSubmit)

        var discarded = input
        discarded.resolveRejection(keep: false)
        XCTAssertEqual(discarded.text, "nova")
        XCTAssertTrue(discarded.canSubmit)
        input.resolveRejection(keep: true)
        XCTAssertEqual(input.text, "anterior\nnova")
        XCTAssertTrue(input.canSubmit)
    }

    func testResetDropsInFlightTextAndLateCompletionDoesNotResurrectIt() {
        var input = ConversationInput()
        input.text = "anterior"
        let original = input.submit()
        input = ConversationInput()
        input.complete(rejecting: original)
        XCTAssertNil(input.rejected)
        XCTAssertEqual(input.text, "")
        XCTAssertFalse(input.canSubmit)
    }

    func testHistoryPinsEarlierMessagesAndAllowsExplicitReturnToLatest() {
        var rows = Array(0..<510)
        var window = ConversationWindow(count: rows.count)
        XCTAssertEqual(window.rows(in: rows).count, 48)
        XCTAssertEqual(window.rows(in: rows).first, 462)
        window.showEarlier()
        XCTAssertFalse(window.following)
        rows.append(510)
        rows.append(511)
        XCTAssertEqual(window.rows(in: rows).first, 414)
        XCTAssertEqual(window.rows(in: rows).last, 511)
        for _ in 0..<12 { window.showEarlier() }
        XCTAssertEqual(Array(window.rows(in: rows)), rows)
        window.jumpToLatest(count: rows.count)
        XCTAssertTrue(window.following)
        XCTAssertEqual(window.rows(in: rows).first, 464)
        XCTAssertEqual(window.rows(in: rows).last, 511)
    }

    func testSearchIncludesRowsOutsideTheCurrentPage() {
        let rows = ["Lisboa 🪁"] + Array(repeating: "Porto", count: 300)
        let window = ConversationWindow(count: rows.count)
        XCTAssertFalse(window.rows(in: rows).contains("Lisboa 🪁"))
        let matches = ConversationWindow.matches(rows, query: "🪁", text: \.self)
        let search = ConversationWindow(count: matches.count)
        XCTAssertEqual(Array(search.rows(in: matches)), ["Lisboa 🪁"])
        XCTAssertTrue(ConversationWindow.matches(rows, query: "Açores", text: \.self).isEmpty)
        XCTAssertEqual(ConversationWindow.matches(rows, query: "", text: \.self), rows)
    }

    func testCancellingSearchPreservesOlderPageAndVisibleMessageAcrossArrivals() {
        var rows = Array(0..<300)
        var history = ConversationWindow(count: rows.count)
        history.showEarlier()
        history.showEarlier()
        history.setAtEnd(false, covered: false)
        let visibleIndex = history.lowerBound + 17
        let anchor = rows[visibleIndex]
        let first = history.rows(in: rows).first

        var results = ConversationWindow(count: 80)
        results.showEarlier()
        results.jumpToLatest(count: 1)
        rows.append(contentsOf: 300..<320)
        history.setAtEnd(true, covered: true)

        XCTAssertFalse(history.followsTail(covered: false))
        XCTAssertEqual(history.rows(in: rows).first, first)
        XCTAssertEqual(history.rows(in: rows)[visibleIndex], anchor)
        XCTAssertEqual(history.rows(in: rows).last, 319)
    }

    func testCancellingSearchFollowsNewArrivalsOnlyWhenPreviouslyAtEnd() {
        var history = ConversationWindow(count: 300)
        history.setAtEnd(true, covered: false)
        history.setAtEnd(false, covered: true)
        XCTAssertFalse(history.followsTail(covered: true))
        XCTAssertTrue(history.followsTail(covered: false))
    }
}
