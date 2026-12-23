import Foundation
import XCTest
@testable import XauXatNext

final class AttachmentProgressTests: XCTestCase {
    func testCancellationBelongsOnlyToCurrentAttempt() throws {
        let current = UUID(), previous = UUID()
        var state = AttachmentProgress(id: current, upload: true)
        XCTAssertNil(state.fraction)
        let json = Data(#"{"completed":1,"total":4,"phase":"transferring"}"#.utf8)
        let report = try JSONDecoder().decode(AttachmentProgress.Report.self, from: json)
        state.update(report, for: previous)
        XCTAssertNil(state.fraction)
        XCTAssertFalse(state.requestCancel(previous))
        state.update(report, for: current)
        XCTAssertEqual(state.fraction, 0.25)
        XCTAssertTrue(state.requestCancel(current))
        XCTAssertFalse(state.requestCancel(current))
        state.update(report, for: current)
        XCTAssertEqual(state.phase, .cancelling)
        state.cancellationUnavailable(previous, late: true)
        XCTAssertEqual(state.phase, .cancelling)
        state.cancellationUnavailable(current, late: true)
        state.update(report, for: current)
        XCTAssertEqual(state.phase, .committing)
        XCTAssertFalse(state.canCancel)
    }

    func testNoSyntheticProgressOrEarlyCancellationSuccess() {
        let ticket = UUID()
        var state = AttachmentProgress(id: ticket, upload: false)
        XCTAssertTrue(state.requestCancel(ticket))
        state.cancellationUnavailable(ticket, late: false)
        XCTAssertTrue(state.canCancel)
        state.update(.init(completed: 8, total: 3, phase: .transferring), for: ticket)
        XCTAssertNil(state.fraction)
        state.update(.init(completed: 2, total: 3, phase: .cancelling), for: ticket)
        XCTAssertFalse(state.canCancel)
        state.update(.init(completed: 2, total: 3, phase: .transferring), for: ticket)
        XCTAssertEqual(state.phase, .cancelling)
    }
}
