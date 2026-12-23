import Foundation
import XCTest
@testable import XauXatNext

final class ShareCommitTests: XCTestCase {
    func testRetryOnlyAfterConfirmedRefusalAndNeverAutomatically() throws {
        let id = UUID()
        var pending: UUID? = id
        var attempts = 0
        var finished = 0
        func send(_ issue: PairedFailure?) throws {
            try XauShareCommit.send(id, consume: {
                guard let value = pending else { throw PairedFailure.refused }
                pending = nil
                return value
            }, submit: {
                XCTAssertNil(pending)
                attempts += 1
                if let issue { throw issue }
            }, restore: { pending = $0 }, finish: { finished += 1 })
        }
        XCTAssertThrowsError(try send(.network)) { XCTAssertEqual($0 as? XauShareCommit, .restored) }
        XCTAssertEqual(pending, id)
        XCTAssertEqual(attempts, 1)
        try send(nil)
        XCTAssertNil(pending)
        XCTAssertThrowsError(try send(nil)) { XCTAssertEqual($0 as? XauShareCommit, .pending) }
        XCTAssertEqual(attempts, 2)
        pending = id
        XCTAssertThrowsError(try send(.uncertain)) { XCTAssertEqual($0 as? XauShareCommit, .uncertain) }
        XCTAssertNil(pending)
        XCTAssertThrowsError(try send(nil))
        XCTAssertEqual(attempts, 3)
        XCTAssertEqual(finished, 3)
    }
}
