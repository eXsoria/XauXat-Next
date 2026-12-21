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
    private var handler: ((TorRoute?) -> Void)?

    private override init() {
        super.init()
        let center = NotificationCenter.default
        for event in [UIApplication.willResignActiveNotification,
                      UIApplication.protectedDataWillBecomeUnavailableNotification,
                      UIApplication.didEnterBackgroundNotification] {
            center.addObserver(self, selector: #selector(suspendRoute), name: event, object: nil)
        }
        for event in [UIApplication.didBecomeActiveNotification,
                      UIApplication.protectedDataDidBecomeAvailableNotification] {
            center.addObserver(self, selector: #selector(resumeRoute), name: event, object: nil)
        }
    }

    // Only the engine owner may call this, after the network policy gate.
    // The local composer and demo do not start a Tor process.
    func start(onRoute: @escaping (TorRoute?) -> Void) {
        stop()
        handler = onRoute
        onRoute(nil)
        resumeRoute()
    }

    func stop() {
        suspendRoute()
        handler = nil
    }

    private var foreground: Bool {
        UIApplication.shared.applicationState == .active && UIApplication.shared.isProtectedDataAvailable
    }

    @objc private func suspendRoute() {
        monitor?.cancel()
        monitor = nil
        reset(nil)
    }

    @objc private func resumeRoute() {
        guard handler != nil, monitor == nil, foreground else { return }
        let observer = NWPathMonitor()
        monitor = observer
        observer.pathUpdateHandler = { [weak self, weak observer] path in
            DispatchQueue.main.async {
                guard let self, let observer, self.monitor === observer else { return }
                guard self.foreground, path.status == .satisfied, path.supportsIPv4 || path.supportsIPv6 else {
                    self.reset(nil)
                    return
                }
                let kind: TorRoute.Path = path.usesInterfaceType(.wifi) ? .wifi :
                    path.usesInterfaceType(.cellular) ? .cellular : .otherOnline
                self.reset(TorPath(kind: kind, ipv4: path.supportsIPv4, ipv6: path.supportsIPv6))
            }
        }
        observer.start(queue: .main)
    }

    private func reset(_ path: TorPath?) {
        let revoke = permission.route != nil
        permission.reset(path)
        if revoke { handler?(nil) }
        validate(permission.token)
    }

    private func validate(_ token: TorPermit) {
        guard token === permission.token else { return }
        let path = permission.path
        worker.async { [control, weak self] in
            let port = try? control.check(path, token: token)
            guard path != nil else { return }
            DispatchQueue.main.async {
                guard let self, token === self.permission.token else { return }
                guard self.foreground else {
                    self.suspendRoute()
                    return
                }
                if self.permission.complete(token, port: port) {
                    if self.permission.route != nil { self.handler?(nil) }
                    if token === self.permission.token { self.handler?(self.permission.route) }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                    self?.validate(token)
                }
            }
        }
    }
}
