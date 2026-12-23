import UIKit

// Simulator fixture only. No chat, account, network or production target.
@main @MainActor final class ProbeApp: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let config = UISceneConfiguration(name: nil, sessionRole: session.role)
        config.delegateClass = ProbeScene.self
        return config
    }
}

@MainActor final class ProbeScene: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private let button = UIButton(type: .system)
    private var generation = 0
    private var active: Int64?
    private var clicked = false
    private var paused = false
    private var opening = false

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
               options connectionOptions: UIScene.ConnectionOptions) {
        let host = UIWindow(windowScene: scene as! UIWindowScene)
        let root = UIViewController()
        root.view = button
        button.addTarget(self, action: #selector(click), for: .touchUpInside)
        host.rootViewController = root
        window = host
        host.makeKeyAndVisible()
    }

    @objc private func click() {
        precondition(Thread.isMainThread)
        clicked = true
    }

    private func pulse(_ run: Int) -> Bool {
        guard run == generation else { return false }
        clicked = false
        button.sendActions(for: .touchUpInside)
        precondition(clicked)
        return true
    }

    private func report(_ state: String) {
        button.setTitle(state, for: .normal)
        // The script reads only these short, fixed test markers.
        try! state.write(to: URL.documentsDirectory.appending(path: "state"),
                         atomically: true, encoding: .utf8)
    }

    private func accept(_ id: Int64, run: Int) -> Bool {
        guard run == generation else { return false }
        opening = false
        active = id
        report(paused ? "resumed" : "ready")
        return true
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        guard active == nil, !opening else { return }
        opening = true
        generation += 1
        let run = generation
        Task.detached {
            do {
                try await stressSessions()
                let id = try call(.open)
                // Require a UI event with the session open before polling.
                _ = try call(.ping, id, 42)
                guard await self.pulse(run) else { return try closeAndCheck(id) }
                let reply = try event(id)
                let last = try event(id)
                precondition(reply == .pong(42) && last == .idle)
                _ = try call(.ping, id, 43)
                if !(await self.accept(id, run: run)) { try closeAndCheck(id) }
            } catch { fatalError("session check failed") }
        }
    }

    func sceneDidEnterBackground(_ scene: UIScene) {
        generation += 1
        opening = false
        guard let id = active else { return }
        active = nil
        let token = UIApplication.shared.beginBackgroundTask(expirationHandler: nil)
        Task {
            do {
                try await Task.detached { try closeAndCheck(id) }.value
                paused = true
                report("paused")
            } catch { fatalError("session close failed") }
            if token != .invalid { UIApplication.shared.endBackgroundTask(token) }
        }
    }
}
