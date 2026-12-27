import Foundation
import Network
import UIKit

@MainActor
final class EmbeddedTor: NSObject {
    static let shared = EmbeddedTor()
    private let worker = DispatchQueue(label: "pt.exsoria.xauxat.next.tor", qos: .utility)
    private let control = TorWorker(channel: TorControl())
    private var monitor: NWPathMonitor?
    private var permission = TorPermission()
    private let subscribers = TorSubscribers()
    private let legacyID = UUID()
    private var scheduled: UUID?
    /// Conversations with a call. Their signalling has to survive the
    /// system call screen covering the app.
    private var calls = Set<UUID>()

    private override init() {
        super.init()
        let center = NotificationCenter.default
        for event in [UIApplication.willResignActiveNotification,
                      UIApplication.protectedDataWillBecomeUnavailableNotification,
                      UIApplication.didEnterBackgroundNotification] {
            center.addObserver(self, selector: #selector(left), name: event, object: nil)
        }
        for event in [UIApplication.didBecomeActiveNotification,
                      UIApplication.protectedDataDidBecomeAvailableNotification] {
            center.addObserver(self, selector: #selector(resumeRoute), name: event, object: nil)
        }
    }

    // Compatibility for the single-conversation owner.
    func start(onRoute: @escaping (TorRoute?) -> Void) {
        subscribe(legacyID, onRoute: onRoute)
    }

    func stop() {
        unsubscribe(legacyID)
    }

    // One stable, local subscription per authorized engine. All conversations
    // share one provider, NWPathMonitor and validation loop.
    func subscribe(_ id: UUID, onRoute: @escaping (TorRoute?) -> Void) {
        if !foreground { suspendRoute() }
        subscribers.subscribe(id, onRoute: onRoute)
        resumeRoute()
    }

    func unsubscribe(_ id: UUID) {
        subscribers.unsubscribe(id)
        if subscribers.isEmpty { suspendRoute() }
    }

    func retry(_ id: UUID) {
        guard foreground else { suspendRoute(); return }
        if permission.route != nil { subscribers.replay(id) }
        else { retry() }
    }

    func retry() {
        guard foreground else { suspendRoute(); return }
        resumeRoute()
        // Never interrupt a running check or restart a healthy listener.
        if permission.route == nil, permission.path != nil, scheduled != nil {
            validate(permission.token)
        }
    }

    private var foreground: Bool {
        XauCallPresence.open(UIApplication.shared.applicationState,
                             protected: UIApplication.shared.isProtectedDataAvailable, call: !calls.isEmpty)
    }

    func holdForCall(_ id: UUID, _ held: Bool) {
        if held { calls.insert(id) } else { calls.remove(id) }
        if !foreground { suspendRoute() }
    }

    @objc private func left(_ event: Notification) {
        if XauCallPresence.closes(on: event.name, call: !calls.isEmpty) { suspendRoute() }
    }

    private func suspendRoute() {
        monitor?.cancel()
        monitor = nil
        reset(nil)
    }

    @objc private func resumeRoute() {
        guard !subscribers.isEmpty, monitor == nil, foreground else { return }
        let observer = NWPathMonitor()
        monitor = observer
        observer.pathUpdateHandler = { [weak self, weak observer] path in
            // The monitor is started on DispatchQueue.main below. Revoke a
            // changed path before the next queued validation can be delivered.
            MainActor.assumeIsolated {
                guard let self, let observer, self.monitor === observer else { return }
                guard self.foreground else { self.suspendRoute(); return }
                guard path.status == .satisfied, path.supportsIPv4 || path.supportsIPv6 else {
                    self.reset(nil)
                    return
                }
                let kind: TorRoute.Path = path.usesInterfaceType(.wifi) ? .wifi :
                    path.usesInterfaceType(.cellular) ? .cellular : .otherOnline
                let interfaces = path.availableInterfaces.filter { path.usesInterfaceType($0.type) }
                self.reset(TorPath(kind: kind, ipv4: path.supportsIPv4, ipv6: path.supportsIPv6,
                                   interfaces: Set(interfaces.map { $0.index }),
                                   gateways: Set(path.gateways.map { String(describing: $0).hashValue })))
            }
        }
        observer.start(queue: .main)
    }

    private func reset(_ path: TorPath?) {
        guard permission.transition(to: path) else { return }
        let token = permission.token
        scheduled = nil
        subscribers.publish(nil)
        validate(token)
    }

    private func validate(_ token: TorPermit) {
        guard token === permission.token else { return }
        scheduled = nil
        let path = permission.path
        worker.async { [control, weak self] in
            let result = Result { try control.check(path, token: token) }
            guard path != nil else { return }
            DispatchQueue.main.async {
                guard let self, token === self.permission.token else { return }
                guard self.foreground else {
                    self.suspendRoute()
                    return
                }
                if self.permission.complete(token, port: try? result.get()) {
                    // Revoke for every engine before announcing a changed port.
                    self.subscribers.publish(nil)
                    if token === self.permission.token { self.subscribers.publish(self.permission.route) }
                }
                // A failed control stream is terminal for this process. A
                // missing circuit is not: continue checking even when idle.
                guard token === self.permission.token, case .success = result else { return }
                let next = UUID()
                self.scheduled = next
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                    guard let self, self.scheduled == next else { return }
                    self.validate(token)
                }
            }
        }
    }
}
