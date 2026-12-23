import Foundation

// Scope the confirmation to this particular unlocked conversation.
// The owner's receipt of a server DEL can come later than the local block.
struct ContactBlock: Identifiable, Sendable {
    let id: UUID

    enum Operation: String, Sendable { case block, revoke }
    enum Outcome: Equatable { case stale, refused, pending, done }

    static func resumeRemoval(_ snapshot: PairedSnapshot?, connected: Bool,
                              occupied: Bool, attempted: Bool) -> Bool {
        connected && !occupied && !attempted && permits(.revoke, snapshot)
    }

    static func permits(_ operation: Operation, _ snapshot: PairedSnapshot?) -> Bool {
        switch operation {
        case .block: return snapshot?.phase == .active
        case .revoke: return snapshot?.phase == .blocked && snapshot?.revocationPending == true
        }
    }

    // Reconcile even when the response was lost. Neither an exception nor
    // a successful return alone can decide the new on-disk state.
    @MainActor
    func run(_ operation: Operation, current: () -> Bool, read: () async throws -> PairedSnapshot?,
             perform: () async throws -> Void) async throws -> Outcome {
        guard current(), let before = try await read(), current(), Self.permits(operation, before) else {
            return .stale
        }
        do { try await perform() } catch { }
        guard current(), let after = try await read(), current() else { return .stale }
        if operation == .block && after.phase == .active { return .refused }
        guard after.phase == .blocked, let pending = after.revocationPending else {
            throw PairedFailure.uncertain
        }
        return pending ? .pending : .done
    }
}
