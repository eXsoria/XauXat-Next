import Foundation

typealias Policy = XauXatOutboundDeliveryPolicy
let delays = [-1, 0, 1, 2, 3, 10].map { Policy.recoveryDelay(attempt: $0) }
precondition(delays == [8, 8, 20, 45, 90, 90])
func budget(_ remaining: TimeInterval, pending: Bool = true) -> Int {
    Policy.suspendTimeout(defaultTimeout: 2, backgroundTimeRemaining: remaining, hasPendingDelivery: pending)
}
precondition(budget(4) == 1)
precondition(budget(12.7) == 7)
precondition(budget(200) == 60)
precondition(budget(300) == 25)
precondition(budget(.infinity) == 25)
precondition(budget(.nan) == 25)
precondition(budget(12, pending: false) == 2)
precondition(budget(299.9) == 60)
precondition(budget(.nan, pending: false) == 2)
precondition(Policy.suspendTimeout(defaultTimeout: 45, backgroundTimeRemaining: .infinity,
                                  hasPendingDelivery: true) == 45)
