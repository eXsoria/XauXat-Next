import XCTest
@testable import XauXatNext

final class InvitationCancellationTests: XCTestCase {
    private typealias Request = InvitationCancellation

    private func snapshot(_ phase: PairedSnapshot.Phase = .invalidated, pending: Bool? = nil,
                          confirming: Bool = false, deleted: Bool = false, name: String = "") throws -> PairedSnapshot {
        var wire: [String: Any] = [
            "phase": phase.rawValue, "rows": [], "name": name, "confirmation_pending": confirming,
            "link": phase == .inviting ? "simplex:/invitation#/fixture" : ""
        ]
        if let pending { wire["revocation_pending"] = pending }
        if deleted { wire["contact_deleted"] = true }
        return try PairedSnapshot(data: JSONSerialization.data(withJSONObject: wire))
    }

    @MainActor
    func testDeletedContactRequiresExplicitForgetBeforeLocalRelease() async throws {
        let pending = try snapshot(pending: true, deleted: true)
        let done = try snapshot(pending: false, deleted: true)
        XCTAssertThrowsError(try snapshot(deleted: true))
        XCTAssertThrowsError(try snapshot(.blocked, pending: true, deleted: true))
        XCTAssertThrowsError(try snapshot(pending: true, deleted: true, name: "profile"))
        XCTAssertTrue(pending.contactDeleted)
        XCTAssertNil(pending.contactToken)
        try await check(.retry, [pending], online: false, operations: [], expected: .pending)
        try await check(.retry, [pending, done], operations: [.revoke], expected: .release)
        try await check(.retry, [pending, pending], fail: .revoke, operations: [.revoke], expected: .pending)
        try await check(.retry, [pending, snapshot(pending: false)], operations: [.revoke], expected: .stale)
        try await check(.forget, [pending, done], online: false, operations: [.forgetContact], expected: .release)
        try await check(.forget, [pending, pending], operations: [.forgetContact], expected: .stale)
        try await check(.forget, [pending], lockAfter: .forgetContact, operations: [.forgetContact], expected: .stale)
        try await check(.forget, [snapshot(pending: true)], online: false, operations: [], expected: .release)
    }

    func testOnlyCancelledInvitationsMayCarryARevocation() throws {
        let original = try snapshot()
        let pending = try snapshot(pending: true)
        let confirmed = try snapshot(pending: false)
        XCTAssertNil(original.revocationPending)
        for phase in [PairedSnapshot.Phase.inviting, .joining, .consent, .active] {
            XCTAssertThrowsError(try snapshot(phase, pending: false))
            XCTAssertThrowsError(try snapshot(phase, pending: true))
        }
        XCTAssertThrowsError(try snapshot(pending: true, confirming: true))
        for choice in [Request.Choice.cancel, .retry, .forget] {
            let request = Request(id: UUID(), choice: choice)
            XCTAssertFalse(request.accepts(nil))
            XCTAssertFalse(request.accepts(try snapshot(.active)))
            XCTAssertFalse(request.accepts(confirmed))
            XCTAssertEqual(request.accepts(original), choice == .cancel)
            XCTAssertEqual(request.accepts(pending), choice != .cancel)
        }
    }

    @MainActor
    private func check(_ choice: Request.Choice, _ snapshots: [PairedSnapshot], online: Bool = true,
                       fail: Request.Operation? = nil, lockAfter: Request.Operation? = nil,
                       operations: [Request.Operation], expected: Request.Outcome,
                       file: StaticString = #filePath, line: UInt = #line) async throws {
        var reads = snapshots[...]
        var seen = [Request.Operation]()
        var current = true
        let request = Request(id: UUID(), choice: choice)
        let outcome = try await request.run(current: { current }, online: { online }, read: {
            try XCTUnwrap(reads.popFirst(), file: file, line: line)
        }, perform: { operation in
            seen.append(operation)
            if lockAfter == operation { current = false }
            if fail == operation { throw PairedFailure.network }
        })
        XCTAssertTrue(reads.isEmpty, file: file, line: line)
        XCTAssertEqual(seen, operations, file: file, line: line)
        XCTAssertEqual(outcome, expected, file: file, line: line)
    }

    @MainActor
    func testCancellationAlwaysPrecedesRemovalAndRequiresDurableConfirmation() async throws {
        let pending = try snapshot(pending: true)
        for phase in [PairedSnapshot.Phase.inviting, .joining, .consent, .invalidated] {
            try await check(.cancel, [snapshot(phase), pending, snapshot(pending: false)],
                            operations: [.cancel, .revoke], expected: .release)
        }
        try await check(.cancel, [snapshot(.joining), pending, pending],
                        operations: [.cancel, .revoke], expected: .pending)
        try await check(.cancel, [snapshot(.consent), snapshot()], fail: .cancel,
                        operations: [.cancel], expected: .refused)
        try await check(.cancel, [snapshot(.joining), pending], fail: .cancel,
                        operations: [.cancel], expected: .pending)
    }

    @MainActor
    func testOfflineAndLostResponsesKeepRetryWithoutAnotherCancel() async throws {
        let pending = try snapshot(pending: true)
        try await check(.cancel, [snapshot(.inviting), pending], online: false,
                        operations: [.cancel], expected: .pending)
        try await check(.retry, [pending], online: false, operations: [], expected: .pending)
        try await check(.retry, [pending, pending], fail: .revoke,
                        operations: [.revoke], expected: .pending)
        try await check(.retry, [pending, snapshot(pending: false)], fail: .revoke,
                        operations: [.revoke], expected: .release)
        try await check(.forget, [pending], online: false, operations: [], expected: .release)
        try await check(.forget, [snapshot()], operations: [], expected: .stale)
    }

    @MainActor
    func testAcceptanceAndLockInvalidateAnOpenAlertOrInFlightCommand() async throws {
        let invite = try snapshot(.inviting)
        let active = try snapshot(.active)
        let pending = try snapshot(pending: true)
        for choice in [Request.Choice.cancel, .retry, .forget] {
            try await check(choice, [active], operations: [], expected: .stale)
        }
        try await check(.cancel, [invite, active], fail: .cancel, operations: [.cancel], expected: .stale)
        try await check(.cancel, [invite], lockAfter: .cancel, operations: [.cancel], expected: .stale)
        try await check(.retry, [pending], lockAfter: .revoke, operations: [.revoke], expected: .stale)
        let request = Request(id: UUID(), choice: .forget)
        var current = true
        let outcome = try await request.run(current: { current }, online: { true }, read: {
            current = false
            return pending
        }, perform: { _ in XCTFail("No operation after lock") })
        XCTAssertEqual(outcome, .stale)
    }

    @MainActor
    func testUnreadableResultCannotReleaseASlot() async throws {
        let request = Request(id: UUID(), choice: .retry)
        let pending = try snapshot(pending: true)
        var attempted = false
        do {
            _ = try await request.run(current: { true }, online: { true }, read: {
                if attempted { throw PairedFailure.uncertain }
                return pending
            }, perform: { _ in attempted = true })
            XCTFail("Expected to reopen the handle before deciding")
        } catch {
            XCTAssertEqual(error as? PairedFailure, .uncertain)
        }
    }
}
