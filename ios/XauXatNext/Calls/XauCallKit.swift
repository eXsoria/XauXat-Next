import CallKit
import Foundation

/// The system call screen for XauXat calls. It carries no contact
/// identifier: the handle is the random id of the native call, the name is
/// chosen by the caller of this type, and calls stay out of Recents.
@MainActor
final class XauCallKit: NSObject {
    struct Handlers {
        /// Answer in the engine. `false` fails the system action.
        var answer: (CallLedger.Key) -> Bool = { _ in false }
        var end: (CallLedger.Key) -> Void = { _ in }
        var mute: (CallLedger.Key, Bool) -> Bool = { _, _ in false }
    }

    static var configuration: CXProviderConfiguration {
        let value = CXProviderConfiguration()
        value.supportsVideo = false
        value.supportedHandleTypes = [.generic]
        value.includesCallsInRecents = false
        value.maximumCallGroups = 1
        value.maximumCallsPerCallGroup = 1
        return value
    }

    /// Who ended a call the engine is told about.
    enum Origin: Equatable { case system, app, reset }

    var handlers = Handlers()
    /// Told with every end the engine is told about. Tests use it to tell
    /// the system dropping a call from the adapter ending one.
    var observe: ((CallLedger.Key, Origin) -> Void)?
    // End actions the app itself asked the system for.
    private var requested: Set<UUID> = []
    /// Only this type changes it. Tests put a call in it that the
    /// simulator's call service would drop.
    var ledger = CallLedger()
    private let provider: CXProvider
    private let controller = CXCallController()

    /// How long to wait for the system to accept a call. Without the VoIP
    /// background mode it never answers at all.
    static let patience: TimeInterval = 5

    /// The app's only provider. iOS keeps one call source per app: a second
    /// provider in the process, or one being invalidated, makes the system
    /// end the calls the app is showing. So this is never invalidated.
    static let shared = XauCallKit()

    private override init() {
        provider = CXProvider(configuration: Self.configuration)
        super.init()
        provider.setDelegate(self, queue: .main)
    }

    /// Rings on the system screen. `false` when it is a repeat, the line is
    /// busy, or the system refused; the caller then leaves the call alone.
    @discardableResult
    func incoming(_ key: CallLedger.Key, name: String?) async -> Bool {
        guard case .incoming(let native, let shown) = ledger.incoming(key, name: name) else { return false }
        let update = Self.update(native, name: shown)
        if await settled(native, { [provider] in provider.reportNewIncomingCall(with: native, update: update, completion: $0) }) {
            return stillCurrent(native, key)
        }
        _ = ledger.refused(native)
        return false
    }

    @discardableResult
    func outgoing(_ key: CallLedger.Key, name: String?) async -> Bool {
        guard case .outgoing(let native, let shown) = ledger.outgoing(key, name: name) else { return false }
        let action = CXStartCallAction(call: native, handle: CXHandle(type: .generic, value: native.uuidString))
        let transaction = CXTransaction(action: action)
        if await settled(native, { [controller] in controller.request(transaction, completion: $0) }) {
            guard stillCurrent(native, key) else { return false }
            provider.reportCall(with: native, updated: Self.update(native, name: shown))
            return true
        }
        _ = ledger.refused(native)
        return false
    }

    // A lock or remote end can win while CallKit is deciding.
    private func stillCurrent(_ native: UUID, _ key: CallLedger.Key) -> Bool {
        guard ledger.native == native, ledger.current == key else {
            provider.reportCall(with: native, endedAt: nil, reason: .failed)
            return false
        }
        return true
    }

    func connected(_ key: CallLedger.Key, outgoing: Bool) {
        guard case .connected(let native) = ledger.connected(key) else { return }
        if outgoing { provider.reportOutgoingCall(with: native, connectedAt: nil) }
    }

    func ended(_ key: CallLedger.Key, failed: Bool = false, elsewhere: Bool = false) {
        guard case .ended(let native, let end) = ledger.ended(key, failed: failed, elsewhere: elsewhere) else { return }
        let reason: CXCallEndedReason
        switch end {
        case .remote: reason = .remoteEnded
        case .unanswered: reason = .unanswered
        case .failed: reason = .failed
        case .answeredElsewhere: reason = .answeredElsewhere
        }
        provider.reportCall(with: native, endedAt: nil, reason: reason)
    }

    /// The user hung up inside the app.
    func hangUp(_ key: CallLedger.Key) async {
        guard ledger.current == key, let native = ledger.native else { return }
        // The delegate closes the ledger and tells the engine.
        let transaction = CXTransaction(action: CXEndCallAction(call: native))
        // The delegate may perform the action after the request completes.
        requested.insert(native)
        guard await settled(nil, { [controller] in controller.request(transaction, completion: $0) }) else {
            // The system did not take the action: close it here.
            requested.remove(native)
            if let key = ledger.hangUp(native) { end(key, .app) }
            provider.reportCall(with: native, endedAt: nil, reason: .failed)
            return
        }
    }

    /// The user answered inside the app. The system screen follows. Nothing
    /// is asked for a call the system screen already answered.
    func answer(_ key: CallLedger.Key) async {
        guard let native = ledger.answerable(key) else { return }
        let transaction = CXTransaction(action: CXAnswerCallAction(call: native))
        _ = await settled(nil, { [controller] in controller.request(transaction, completion: $0) })
    }

    /// The system dropped every call of the app. The engine is told; the
    /// system is told nothing, it no longer has the call.
    func reset() {
        requested.removeAll()
        if let key = ledger.reset() { end(key, .reset) }
    }

    private func end(_ key: CallLedger.Key, _ origin: Origin) {
        observe?(key, origin)
        handlers.end(key)
    }

    func lock() {
        // An end action still on its way finds no call and tells nobody.
        requested.removeAll()
        guard let native = ledger.lock() else { return }
        provider.reportCall(with: native, endedAt: nil, reason: .failed)
    }

    /// Waits for the system's verdict, but not for ever. A call the system
    /// accepts after we gave up is ended at once, so nothing rings unowned.
    private func settled(_ late: UUID?, _ work: (@escaping @Sendable (Error?) -> Void) -> Void) async -> Bool {
        await Self.settled(late, patience: Self.patience, drop: { [provider] in
            provider.reportCall(with: $0, endedAt: nil, reason: .failed)
        }, work)
    }

    /// - Parameter drop: ends a call accepted after `patience` ran out.
    static func settled(_ late: UUID?, patience: TimeInterval, drop: @escaping @Sendable (UUID) -> Void,
                        _ work: (@escaping @Sendable (Error?) -> Void) -> Void) async -> Bool {
        let verdict = Verdict()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            verdict.wait(continuation)
            work { error in
                if !verdict.give(error == nil), error == nil, let late { drop(late) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + patience) { _ = verdict.give(false) }
        }
    }

    private final class Verdict: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Bool, Never>?

        func wait(_ continuation: CheckedContinuation<Bool, Never>) {
            lock.lock(); defer { lock.unlock() }
            self.continuation = continuation
        }

        /// `false` when the verdict was already given.
        func give(_ value: Bool) -> Bool {
            lock.lock()
            let waiting = continuation
            continuation = nil
            lock.unlock()
            waiting?.resume(returning: value)
            return waiting != nil
        }
    }

    private static func update(_ native: UUID, name: String) -> CXCallUpdate {
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: native.uuidString)
        update.localizedCallerName = name
        update.hasVideo = false
        update.supportsHolding = false
        update.supportsGrouping = false
        update.supportsUngrouping = false
        update.supportsDTMF = false
        return update
    }
}

// The delegate queue is the main queue, set in init.
extension XauCallKit: CXProviderDelegate {
    nonisolated func providerDidReset(_ provider: CXProvider) {
        MainActor.assumeIsolated {
            reset()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        MainActor.assumeIsolated {
            guard ledger.native == action.callUUID else { action.fail(); return }
            provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: nil)
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        MainActor.assumeIsolated {
            guard let key = ledger.answer(action.callUUID) else { action.fail(); return }
            if handlers.answer(key) { action.fulfill() } else {
                // The engine could not answer: nothing may stay "answered",
                // here or in the app, whose call the system no longer shows.
                // One the app closed by itself keeps its message on screen.
                if ledger.hangUp(action.callUUID) != nil { end(key, .app) }
                action.fail()
                provider.reportCall(with: action.callUUID, endedAt: nil, reason: .failed)
            }
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        MainActor.assumeIsolated {
            if let key = ledger.hangUp(action.callUUID) {
                end(key, requested.contains(action.callUUID) ? .app : .system)
            }
            requested.remove(action.callUUID)
            // Ending a call that is already over still succeeds for the system.
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        MainActor.assumeIsolated {
            guard let key = ledger.current, ledger.native == action.callUUID,
                  handlers.mute(key, action.isMuted) else { action.fail(); return }
            action.fulfill()
        }
    }
}
