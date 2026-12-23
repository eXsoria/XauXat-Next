import Foundation

/// Scope each explicit choice to the session that displayed it. Never retain
/// the QR, the contact's profile or a reference to an open engine in an alert.
struct InvitationCancellation: Identifiable, Sendable {
    enum Choice: Sendable { case cancel, retry, forget }
    enum Operation: String, Sendable { case cancel, revoke, forgetContact = "forget_contact" }
    enum Outcome: Equatable { case stale, refused, pending, release }

    let id: UUID
    let choice: Choice

    func accepts(_ snapshot: PairedSnapshot?) -> Bool {
        guard let snapshot, !snapshot.phase.hasHistory else { return false }
        switch choice {
        case .cancel: return snapshot.revocationPending == nil
        case .retry, .forget: return snapshot.revocationPending == true
        }
    }

    /// There is no background deletion. Only a tap on Cancel or Retry can
    /// attempt DEL, and only after the local cancellation is durable.
    @MainActor
    func run(current: () -> Bool, online: () -> Bool,
             read: () async throws -> PairedSnapshot?,
             perform: (Operation) async throws -> Void) async throws -> Outcome {
        guard current(), let before = try await read(), current(), accepts(before) else { return .stale }
        if choice == .forget {
            guard before.contactDeleted else { return .release }
            // Rotating the slot alone would keep a usable queue credential
            // in the retired encrypted contact. Require a durable discard.
            try await perform(.forgetContact)
            guard current(), let after = try await read(), current(), after.contactDeleted,
                  after.revocationPending == false else { return .stale }
            return .release
        }
        if choice == .cancel {
            var succeeded = true
            do { try await perform(.cancel) }
            catch { succeeded = false }
            guard current(), let local = try await read(), current() else { return .stale }
            guard let pending = local.revocationPending else {
                return local.phase == .active ? .stale : .refused
            }
            if !pending { return .release }
            if !succeeded { return .pending }
        }
        guard online() else { return .pending }
        guard current() else { return .stale }
        do { try await perform(.revoke) }
        catch {
            // A lost response can follow a committed write. Only the fresh
            // snapshot decides whether to release the slot or offer retry.
        }
        guard current(), let after = try await read(), current(), before.contactDeleted == after.contactDeleted,
              let pending = after.revocationPending else { return .stale }
        return pending ? .pending : .release
    }
}
