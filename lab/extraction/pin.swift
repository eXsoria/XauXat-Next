import Foundation

let now = Date(timeIntervalSince1970: 1_000)
var state = XauXatPINAttemptState()
let safe = XauXatPINFailurePolicy.appUnlock(eraseRequested: true, eraseAllowed: false)
precondition(safe == .lock)
for remaining in [2, 1] {
    precondition(state.recordFailure(policy: safe, now: now, uptime: 10) == .retry(remainingAttempts: remaining))
}
precondition(state.recordFailure(policy: safe, now: now, uptime: 10) == .locked(remaining: 3600))
let saved = try JSONEncoder().encode(state)
var restored = try JSONDecoder().decode(XauXatPINAttemptState.self, from: saved)
precondition(restored.lockRemaining(now: now.addingTimeInterval(60), uptime: 1) == 3540)
// A policy change during a previous lock must not trigger a destructive action.
precondition(restored.recordFailure(policy: .destroy, now: now, uptime: 15) == .locked(remaining: 3595))
precondition(restored.failedAttempts == 3)
precondition(restored.lockRemaining(now: now, uptime: 3610) == nil)
precondition(restored.failedAttempts == 0)
precondition(VaultPINRecord.accepts("654321", excluding: []))
precondition(!VaultPINRecord.accepts("654321", excluding: ["654321"]))
precondition(!VaultPINRecord.accepts("12x456", excluding: []))
let erase = XauXatPINFailurePolicy.appUnlock(eraseRequested: true, eraseAllowed: true)
for _ in 0..<2 { _ = restored.recordFailure(policy: erase, now: now, uptime: 50) }
precondition(restored.recordFailure(policy: erase, now: now, uptime: 50) == .destroy)
