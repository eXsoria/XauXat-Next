import XCTest
@testable import XauXatNext

final class ContactBlockTests: XCTestCase {
    private func snapshot(_ phase: String, pending: Bool? = nil, state: UInt8 = 5,
                          overrides: [String: Any] = [:]) throws -> PairedSnapshot {
        var row: [String: Any] = [
            "id": Data(repeating: 3, count: 16).base64EncodedString(),
            "text": "histórico", "state": state, "created_at": 1_798_000_000
        ]
        row.merge(overrides) { _, value in value }
        var fields: [String: Any] = [
            "phase": phase, "link": "", "confirmation_pending": false,
            "name": "Ana", "rows": [row]
        ]
        if let pending { fields["revocation_pending"] = pending }
        return try PairedSnapshot(data: JSONSerialization.data(withJSONObject: fields))
    }

    func testBlockedHistoryCannotBeMistakenForAnInvitationOrAnActiveConnection() throws {
        for pending in [true, false] {
            let value = try snapshot("blocked", pending: pending)
            XCTAssertTrue(value.phase.hasHistory)
            XCTAssertFalse(value.phase.runsWorkers)
            XCTAssertFalse(value.acceptsFlush)
            XCTAssertFalse(value.awaitingPeer)
            XCTAssertFalse(ContactBlock.permits(.block, value))
            XCTAssertEqual(ContactBlock.permits(.revoke, value), pending)
            XCTAssertEqual(value.rows[0].displayText, "histórico")
            for choice in [InvitationCancellation.Choice.cancel, .retry, .forget] {
                XCTAssertFalse(InvitationCancellation(id: UUID(), choice: choice).accepts(value))
            }
        }
        XCTAssertThrowsError(try snapshot("blocked"))
        for state: UInt8 in [1, 2] {
            XCTAssertThrowsError(try snapshot("blocked", pending: false, state: state))
        }
        for field in ["can_react", "edit_pending", "reaction_pending", "delete_pending"] {
            XCTAssertThrowsError(try snapshot("blocked", pending: false, overrides: [field: true]))
        }
        XCTAssertThrowsError(try snapshot("active", pending: false))
    }

    func testRouteReceivedDuringAnErasureIsEligibleOnceTheSessionBecomesIdle() throws {
        let pending = try snapshot("blocked", pending: true)
        func eligible(_ value: PairedSnapshot?, connected: Bool = true, occupied: Bool = false,
                      attempted: Bool = false) -> Bool {
            ContactBlock.resumeRemoval(value, connected: connected, occupied: occupied, attempted: attempted)
        }
        XCTAssertFalse(eligible(pending, connected: false))
        XCTAssertFalse(eligible(pending, occupied: true))
        XCTAssertTrue(eligible(pending))
        XCTAssertFalse(eligible(pending, attempted: true))
        XCTAssertFalse(eligible(try snapshot("blocked", pending: false)))
        XCTAssertFalse(eligible(try snapshot("active")))
        XCTAssertFalse(eligible(nil))
    }

    func testOnlyDisconnectedUncertainTextCanBeErasedAndNeverRetracted() throws {
        let live = try snapshot("active", state: 3)
        let blocked = try snapshot("blocked", pending: true, state: 3)
        XCTAssertNil(ConversationErasure(live.rows[0]))
        let erase = try XCTUnwrap(ConversationErasure(blocked.rows[0]))
        XCTAssertNil(erase.command(in: live.rows))
        XCTAssertEqual(erase.command(in: blocked.rows)?["op"], "erase")
        let delivered = try snapshot("blocked", pending: false, state: 6)
        let legacyDeadline = Date(timeIntervalSince1970: 1_798_000_030)
        let request = try XCTUnwrap(ConversationErasure(delivered.rows[0]))
        XCTAssertFalse(request.canMarkForEveryone(at: legacyDeadline))
        XCTAssertNil(request.retract(in: delivered.rows, at: legacyDeadline))
        XCTAssertNotNil(request.command(in: delivered.rows))
    }

    @MainActor
    func testReconcileLocalBlockAndRemoteRemovalOnlyFromTheSameUnlockedSession() async throws {
        let active = try snapshot("active")
        let pending = try snapshot("blocked", pending: true)
        let removed = try snapshot("blocked", pending: false)
        let request = ContactBlock(id: UUID())
        func run(_ op: ContactBlock.Operation, _ before: PairedSnapshot, _ after: PairedSnapshot,
                 lock: Bool = false) async throws -> ContactBlock.Outcome {
            var attempted = false
            return try await request.run(op, current: { !lock || !attempted },
                                         read: { attempted ? after : before }, perform: {
                attempted = true
                throw PairedFailure.network
            })
        }
        let rejected = try await run(.block, active, active)
        let saved = try await run(.block, active, pending)
        let lost = try await run(.revoke, pending, pending)
        let done = try await run(.revoke, pending, removed)
        let locked = try await run(.revoke, pending, removed, lock: true)
        XCTAssertEqual(rejected, .refused)
        XCTAssertEqual(saved, .pending)
        XCTAssertEqual(lost, .pending)
        XCTAssertEqual(done, .done)
        XCTAssertEqual(locked, .stale)
        let stale = try await request.run(.revoke, current: { true }, read: { active },
                                          perform: { XCTFail("No DEL before a committed block") })
        XCTAssertEqual(stale, .stale)
    }
}
