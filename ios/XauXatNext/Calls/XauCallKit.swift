import AVFAudio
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
        /// The system gave or took the audio session.
        var audio: (Bool) -> Void = { _ in }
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

    /// One provider for the app: iOS delivers pushes and actions to it.
    static let shared = XauCallKit()

    var handlers = Handlers()
    private(set) var ledger = CallLedger()
    /// How long a call announced by a push may wait for the engine to find
    /// its invitation before it stops ringing.
    var claim: TimeInterval = 20
    private let provider: CXProvider
    private let controller = CXCallController()

    var patience: TimeInterval

    /// - Parameter patience: how long to wait for the system to accept a
    ///   call. Without the VoIP background mode it never answers at all.
    init(patience: TimeInterval = 5) {
        self.patience = patience
        provider = CXProvider(configuration: Self.configuration)
        super.init()
        provider.setDelegate(self, queue: .main)
    }

    // No invalidate on deinit: iOS has one call source per app, and
    // invalidating any provider ends every call the app is showing.

    /// Rings on the system screen. `false` when it is a repeat, the line is
    /// busy, or the system refused; the caller then leaves the call alone.
    @discardableResult
    func incoming(_ key: CallLedger.Key, name: String?) async -> Bool {
        let command = ledger.incoming(key, name: name)
        if case .adopted = command { return true }
        guard case .incoming(let native, let shown) = command else { return false }
        let update = Self.update(native, name: shown)
        if await settled(native, { [provider] in provider.reportNewIncomingCall(with: native, update: update, completion: $0) }) {
            return true
        }
        _ = ledger.refused(native)
        return false
    }

    @discardableResult
    func outgoing(_ key: CallLedger.Key, name: String?) async -> Bool {
        guard case .outgoing(let native, let shown) = ledger.outgoing(key, name: name) else { return false }
        let action = CXStartCallAction(call: native, handle: CXHandle(type: .generic, value: native.uuidString))
        action.contactIdentifier = shown
        let transaction = CXTransaction(action: action)
        if await settled(native, { [controller] in controller.request(transaction, completion: $0) }) {
            provider.reportCall(with: native, updated: Self.update(native, name: shown))
            return true
        }
        _ = ledger.refused(native)
        return false
    }

    /// A VoIP push arrived. iOS ends an app that does not report a call for
    /// it, so this always reports one, and ends it when it cannot ring.
    func woke(_ wake: CallWake?) async {
        switch ledger.woke(id: wake?.id) {
        case .ring(let native):
            let update = Self.update(native, name: CallLedger.protectedName)
            guard await settled(native, { [provider] in
                provider.reportNewIncomingCall(with: native, update: update, completion: $0)
            }) else {
                _ = ledger.refused(native)
                return
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + claim) { [weak self] in
                guard let self, case .ended(let late, _) = self.ledger.unclaimed(native) else { return }
                self.provider.reportCall(with: late, endedAt: nil, reason: .unanswered)
            }
        case .discard(let native):
            let update = Self.update(native, name: CallLedger.protectedName)
            _ = await settled(native, { [provider] in
                provider.reportNewIncomingCall(with: native, update: update, completion: $0)
            })
            provider.reportCall(with: native, endedAt: nil, reason: .unanswered)
        }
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

    /// The user answered inside the app. The system screen follows.
    func answer(_ key: CallLedger.Key) async {
        guard ledger.current == key, let native = ledger.native else { return }
        let transaction = CXTransaction(action: CXAnswerCallAction(call: native))
        _ = await settled(nil, { [controller] in controller.request(transaction, completion: $0) })
    }

    /// Whether the system is showing this call and keeps its audio alive.
    func owns(_ key: CallLedger.Key) -> Bool { ledger.current == key }

    /// The user hung up inside the app.
    func hangUp(_ key: CallLedger.Key) async {
        guard ledger.current == key, let native = ledger.native else { return }
        // The delegate closes the ledger and tells the engine.
        let transaction = CXTransaction(action: CXEndCallAction(call: native))
        guard await settled(nil, { [controller] in controller.request(transaction, completion: $0) }) else {
            // The system did not take the action: close it here.
            if let key = ledger.hangUp(native) { handlers.end(key) }
            provider.reportCall(with: native, endedAt: nil, reason: .failed)
            return
        }
    }

    func lock() {
        guard let native = ledger.lock() else { return }
        provider.reportCall(with: native, endedAt: nil, reason: .failed)
    }

    /// Waits for the system's verdict, but not for ever. A call the system
    /// accepts after we gave up is ended at once, so nothing rings unowned.
    private func settled(_ late: UUID?, _ work: (@escaping @Sendable (Error?) -> Void) -> Void) async -> Bool {
        let verdict = Verdict()
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            verdict.wait(continuation)
            work { [provider] error in
                if !verdict.give(error == nil), error == nil, let late {
                    provider.reportCall(with: late, endedAt: nil, reason: .failed)
                }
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
            handlers.audio(false)
            if let key = ledger.reset() { handlers.end(key) }
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        MainActor.assumeIsolated {
            provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: nil)
            action.fulfill()
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        MainActor.assumeIsolated {
            // Without its conversation the engine cannot answer yet.
            guard !ledger.awaitingEngine, let key = ledger.answer(action.callUUID) else { action.fail(); return }
            if handlers.answer(key) { action.fulfill() } else {
                _ = ledger.hangUp(action.callUUID)
                action.fail()
            }
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        MainActor.assumeIsolated {
            if let key = ledger.hangUp(action.callUUID) { handlers.end(key) }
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

    nonisolated func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        MainActor.assumeIsolated { handlers.audio(true) }
    }

    nonisolated func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        MainActor.assumeIsolated { handlers.audio(false) }
    }
}
