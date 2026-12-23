// XauXat 370, SimpleXApp.swift. See ios/NOTICE.md and LICENSE.reference.
import Combine
import Foundation
import StoreKit

/// The vault actor and UI consult the same in-memory decision. In particular,
/// a queued file write reads it when the actor starts the operation.
private final class XauPlusSnapshot: @unchecked Sendable {
    static let shared = XauPlusSnapshot()
    private let lock = NSLock()
    private var value = XauPlusAccess(includedInBuild: XauXatPlusConfiguration.includedInBuild, status: .checking)

    func read() -> XauPlusAccess {
        lock.lock()
        defer { lock.unlock() }
        return value
    }

    func replace(with next: XauPlusAccess) {
        lock.lock()
        defer { lock.unlock() }
        value = next
    }
}

extension XauPlusAccess {
    static var current: Self { XauPlusSnapshot.shared.read() }
}

@MainActor
final class XauXatPlusEntitlements: ObservableObject {
    static let shared = XauXatPlusEntitlements()
    @Published private(set) var access = XauPlusAccess.current
    @Published private(set) var displayPrice: String?
    @Published private(set) var isRestoring = false
    private let productID = XauXatPlusConfiguration.productID
    private var product: Product?
    private var listener: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var reading: Task<Void, Never>?
    private var renewal: Task<Void, Never>?
    private var revision = UUID()

    private init() {}

    var hasAccess: Bool { access.hasAccess }
    func isAuthorized(for feature: XauXatPlusFeature) -> Bool { access.isAuthorized(for: feature) }

    func start() {
        guard listener == nil else { return }
        listener = Task { [weak self] in
            for await event in StoreKit.Transaction.updates {
                guard !Task.isCancelled, let self else { return }
                let id: String
                switch event {
                case let .verified(transaction), let .unverified(transaction, _):
                    id = transaction.productID
                }
                // A notification triggers a fresh authoritative read. Even a
                // verified update on its own cannot unlock an old purchase.
                if id == self.productID { await self.refresh() }
            }
        }
        becameActive()
    }

    func becameActive() {
        guard !isRestoring else { return }
        Task { await refresh() }
    }

    // Only the settings page needs a localized price. Network availability
    // and successful catalogue lookup are not prerequisites for access.
    func loadPrice() async {
        let fetched = try? await Product.products(for: [productID])
        guard !Task.isCancelled else { return }
        if let item = fetched?.first(where: { $0.id == productID && $0.type == .autoRenewable }),
           let period = item.subscription?.subscriptionPeriod, period.unit == .month, period.value == 1 {
            product = item
            displayPrice = item.displayPrice
        }
        if !isRestoring { await refresh() }
    }

    /// The only caller is the explicit Restore Purchases action.
    func restore() async -> XauPlusAccess.Restore {
        guard !isRestoring else { return .cancelled }
        isRestoring = true
        defer { isRestoring = false }
        do {
            try await AppStore.sync()
        } catch StoreKitError.userCancelled {
            return .cancelled
        } catch {
            return .unavailable
        }
        await refresh()
        return access.restoration
    }

    private func record(_ result: VerificationResult<StoreKit.Transaction>) -> XauPlusRecord {
        switch result {
        case let .verified(transaction):
            return XauPlusRecord(productID: transaction.productID, verified: true,
                                 autoRenewable: transaction.productType == .autoRenewable,
                                 upgraded: transaction.isUpgraded, expiresAt: transaction.expirationDate,
                                 revokedAt: transaction.revocationDate)
        case let .unverified(transaction, _):
            return XauPlusRecord(productID: transaction.productID, verified: false)
        }
    }

    private func refresh() async {
        let request = UUID()
        revision = request
        // A disappearing settings page must not cancel an entitlement
        // update or leave Restore reporting the previous purchase state.
        reading?.cancel()
        renewal?.cancel()
        reading = Task { @MainActor in
            await inspect(request)
            if request == revision { reading = nil }
        }
        while let active = reading { await active.value }
    }

    private func inspect(_ request: UUID) async {
        var current: [XauPlusRecord] = []
        var verifiedID: UInt64?
        for await result in StoreKit.Transaction.currentEntitlements {
            guard request == revision, !Task.isCancelled else { return }
            let item = record(result)
            guard item.productID == productID else { continue }
            current.append(item)
            if case let .verified(transaction) = result, item.autoRenewable,
               !item.upgraded, item.revokedAt == nil {
                verifiedID = transaction.id
                break
            }
        }

        var latest: XauPlusRecord?
        if current.isEmpty, let transaction = await StoreKit.Transaction.latest(for: productID) {
            latest = record(transaction)
        }
        guard request == revision, !Task.isCancelled else { return }
        let status = XauPlusAccess.resolve(productID: productID, current: current, latest: latest,
                                           productAvailable: product != nil, now: Date())
        publish(status)

        // Optional renewal details never delay a subsequent revocation or
        // the restore result. Cancellation of renewal keeps current access.
        guard case let .active(date, _) = status, let verifiedID, let subscription = product?.subscription else { return }
        renewal = Task { @MainActor in
            guard let states = try? await subscription.status, request == revision, !Task.isCancelled else { return }
            for state in states {
                guard case let .verified(transaction) = state.transaction, transaction.id == verifiedID,
                      case let .verified(info) = state.renewalInfo else { continue }
                publish(.active(expiresAt: date, willAutoRenew: info.willAutoRenew))
                break
            }
        }
    }

    private func publish(_ status: XauXatPlusStatus) {
        let next = XauPlusAccess(includedInBuild: XauXatPlusConfiguration.includedInBuild, status: status)
        if access != next {
            XauPlusSnapshot.shared.replace(with: next)
            access = next
        }
        expiry?.cancel()
        expiry = nil
        guard case let .active(date, _) = status, let date else { return }
        let seconds = date.timeIntervalSinceNow
        // A grace-period renewal date can already be in the past.
        let delay = seconds > 0 ? min(seconds + 1, 86_400) : 900
        expiry = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            catch { return }
            await self?.refresh()
        }
    }
}
