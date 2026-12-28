import Combine
import Foundation
import UIKit
import UserNotifications

@MainActor
final class XauNotificationDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    private var early = XauPushInbox()
    private var earlyVerification = XauPendingVerification()
    weak var coordinator: XauNotifications? {
        didSet {
            guard let coordinator else { return }
            if let value = earlyVerification.current() { coordinator.receive(.verification(value)) }
            earlyVerification = XauPendingVerification()
            for envelope in early.envelopes { coordinator.receive(.notice(envelope)) }
            early = XauPushInbox()
        }
    }

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        if let payload = options?[.remoteNotification] as? [AnyHashable: Any],
           let event = XauPushEvent(payload) { receive(event) }
        return true
    }

    private func receive(_ event: XauPushEvent) {
        if let coordinator { coordinator.receive(event) }
        else if case let .notice(envelope) = event { early.append(envelope) }
        else if case let .verification(value) = event { earlyVerification.receive(value) }
    }

    nonisolated private func receiveRemote(_ notification: UNNotification) {
        guard notification.request.trigger is UNPushNotificationTrigger,
              let event = XauPushEvent(notification.request.content.userInfo) else { return }
        Task { @MainActor [weak self] in self?.receive(event) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void) {
        receiveRemote(notification)
        completion([])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completion: @escaping () -> Void) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            receiveRemote(response.notification)
        }
        completion()
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken token: Data) {
        coordinator?.registered(token)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        coordinator?.registrationFailed()
    }

    func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any],
                     fetchCompletionHandler completion: @escaping (UIBackgroundFetchResult) -> Void) {
        if let event = XauPushEvent(userInfo) { receive(event) }
        // A wake-up is not evidence that a message was retrieved.
        completion(.noData)
    }
}

@MainActor
final class XauNotifications: ObservableObject {
    @Published private(set) var mode: XauPushMode = .off
    @Published private(set) var status: XauPushStatus?
    @Published private(set) var busy = false
    @Published private(set) var denied = false
    @Published private(set) var message: String?
    @Published private(set) var available = false
    @Published private(set) var contactIssue = false

    private let lane = PairedLane("notifications")
    private weak var directory: XauConversations?
    private weak var profile: XauProfile?
    private var owner: UUID?
    private var generation = UUID()
    private var route: AnyCancellable?
    private var worker: Task<Void, Never>?
    private var refresh = false
    private var requestedDevice = false
    private var device: String?
    private var registeredDevice: String?
    private var verification = XauPendingVerification()
    private var registrationRetries = XauPushRetries()
    private var registrationTimer: Task<Void, Never>?
    private var contactRetries = XauPushRetries()
    private var contactTimer: Task<Void, Never>?
    private var contacts: Task<Void, Never>?
    private var contactPermit = ProfilePermit()
    private var receivedChanges = false
    private var synchronized: [DirectIdentity: Bool] = [:]
    private var inbox = XauPushInbox()
    private var delivery: Task<Void, Never>?

    private var unlocked: Bool {
        guard let owner, owner == profile?.slotID, owner == directory?.groups.owner,
              let access = directory?.access, profile?.isApproved(access) == true else { return false }
        return UIApplication.shared.isProtectedDataAvailable
    }

    private var foreground: Bool { unlocked && UIApplication.shared.applicationState == .active }

    private func check(_ ticket: UUID) throws {
        guard ticket == generation, !Task.isCancelled, foreground else { throw CancellationError() }
    }

    func lock() {
        generation = UUID()
        worker?.cancel()
        worker = nil
        route = nil
        refresh = false
        clearDevice()
        directory = nil
        profile = nil
        owner = nil
        mode = .off
        available = false
        status = nil
        denied = false
        message = nil
        busy = false
    }

    private func clearDevice() {
        resetContacts()
        requestedDevice = false
        device = nil
        registeredDevice = nil
        registrationTimer?.cancel()
        registrationTimer = nil
        registrationRetries = XauPushRetries()
    }

    func activate(profile: XauProfile, directory: XauConversations) {
        guard profile.allowsExternalInbox, let id = profile.slotID, let access = directory.access, access.notifications != nil,
              directory.groups.owner == id, profile.isApproved(access) else { lock(); return }
        if owner != id || profile !== self.profile || directory !== self.directory {
            lock()
            owner = id
            self.profile = profile
            self.directory = directory
            available = true
            route = directory.groups.$connected.removeDuplicates().dropFirst().sink { [weak self] online in
                if online { Task { @MainActor in self?.resume() } }
            }
        }
        resume()
    }

    private func resume() {
        guard let intent = profile?.pushIntent else {
            inbox = XauPushInbox()
            return
        }
        guard directory?.access?.pushIntent(intent.mode) == intent else {
            inbox = XauPushInbox()
            message = "A configuração mudou. Escolhe novamente o modo de notificações."
            return
        }
        mode = intent.mode
        if mode != .instant { inbox = XauPushInbox() }
        if mode == .off { verification = XauPendingVerification() }
        schedule()
    }

    func choose(_ next: XauPushMode) {
        guard !busy, available, foreground else { return }
        guard next != .off || profile?.pushIntent != nil else { return }
        schedule(choice: next)
    }

    func retry() {
        guard !busy, available, foreground else { return }
        // A lost verification response may already have activated the token.
        // Rechecking registration recovers that case without replaying a code.
        resetContacts()
        registeredDevice = nil
        registrationRetries = XauPushRetries()
        if device == nil { requestedDevice = false }
        resume()
    }

    func registered(_ token: Data) {
        guard unlocked, mode != .off, requestedDevice, !token.isEmpty else { return }
        let next = XauPushCommand.hex(token)
        if next != device {
            resetContacts()
            if device != nil { verification = XauPendingVerification() }
            device = next
            registeredDevice = nil
        }
        schedule()
    }

    func registrationFailed() {
        guard unlocked, mode != .off, requestedDevice else { return }
        requestedDevice = false
        message = "O iOS não conseguiu registar este dispositivo. Tenta novamente."
        retryRegistration(waitingForApple: true)
    }

    private func verify(_ value: XauPushChallenge) {
        guard !unlocked || (mode != .off && (status?.state != .active || registeredDevice == nil)) else { return }
        verification.receive(value)
        guard unlocked, device != nil else { return }
        schedule()
    }

    private func retryRegistration(waitingForApple: Bool = false) {
        guard registrationTimer == nil, !denied, foreground,
              let delay = registrationRetries.next(waitingForApple: waitingForApple) else { return }
        let ticket = generation
        registrationTimer = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: delay) } catch { return }
            guard let self, ticket == self.generation else { return }
            self.registrationTimer = nil
            guard self.foreground, !self.busy else { return }
            if self.device == nil { self.requestedDevice = false }
            self.registeredDevice = nil
            self.resume()
        }
    }

    private func retryContacts() {
        guard contactTimer == nil, let delay = contactRetries.next() else { return }
        let permit = contactPermit
        contactTimer = Task { @MainActor [weak self] in
            do { try await Task.sleep(nanoseconds: delay) } catch { return }
            guard let self, permit === self.contactPermit else { return }
            self.contactTimer = nil
            self.contactsChanged()
        }
    }

    /// Tor, APNs and a foreground transition can arrive during an exchange.
    /// Coalesce them into one later pass instead of racing two registrations.
    private func schedule(choice: XauPushMode? = nil) {
        guard available, foreground, let profile, let owner, let access = directory?.access else { return }
        if busy { refresh = true; return }
        registrationTimer?.cancel()
        registrationTimer = nil
        busy = true
        let ticket = generation
        worker = Task { @MainActor in
            defer {
                if ticket == generation {
                    busy = false
                    worker = nil
                    contactsChanged()
                }
            }
            do {
                try check(ticket)
                if let choice, let intent = access.pushIntent(choice) {
                    try await profile.choosePush(intent, owner: owner)
                    try check(ticket)
                    mode = choice
                    verification = XauPendingVerification()
                    if choice != .instant { inbox = XauPushInbox() }
                    clearDevice()
                    denied = false
                    if choice == .off && !profile.otherIdentitiesUsePush {
                        UIApplication.shared.unregisterForRemoteNotifications()
                    }
                }
                repeat {
                    refresh = false
                    try check(ticket)
                    guard let intent = profile.pushIntent, intent == access.pushIntent(mode) else { return }
                    message = nil
                    try await sync(owner: owner, ticket: ticket)
                } while refresh
                if mode != .off && !denied && status?.available == true &&
                    (device == nil || status?.state == .verifying) {
                    retryRegistration(waitingForApple: true)
                } else if status?.state == .active {
                    registrationRetries = XauPushRetries()
                }
            } catch is CancellationError {
                return
            } catch {
                guard ticket == generation else { return }
                switch error as? PairedFailure {
                case .network, .blocked: message = "Sem ligação ao servidor de notificações pelo Tor. Tenta novamente."
                case .full: message = "O serviço está ocupado. Tenta novamente."
                case .refused, .invalid:
                    message = "O servidor recusou o pedido. Repete a verificação."
                default: message = "Não foi possível confirmar a alteração. Verifica o estado e tenta novamente."
                }
                if let failure = error as? PairedFailure,
                   [.network, .blocked, .full, .uncertain, .refused].contains(failure) {
                    retryRegistration()
                }
            }
        }
    }

    private func requestDevice(ticket: UUID) async throws {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        try check(ticket)
        let allowed: Bool
        switch settings.authorizationStatus {
        case .notDetermined:
            allowed = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            try check(ticket)
        case .authorized, .provisional, .ephemeral: allowed = true
        default: allowed = false
        }
        denied = !allowed
        guard allowed else {
            clearDevice()
            message = "Permite as notificações do XauXat nas Definições do iOS."
            return
        }
        if device == nil {
            message = "A aguardar o registo do dispositivo na Apple…"
            if !requestedDevice {
                requestedDevice = true
                UIApplication.shared.registerForRemoteNotifications()
            }
        }
    }

    private func sync(owner: UUID, ticket: UUID) async throws {
        guard let directory, let config = directory.access?.notifications else { return }
        let groups = directory.groups
        guard let engine = try await groups.notificationEngine(for: owner, create: mode != .off) else { return }
        try check(ticket)
        let current = try await lane.run { try engine.pushStatus() }
        try check(ticket)
        status = current
        guard current.available else {
            message = "O serviço de notificações está indisponível nesta versão."
            return
        }
        if mode == .off && current.state == .off { return }
        if mode != .off {
            try await requestDevice(ticket: ticket)
            guard device != nil else { return }
        }
        guard groups.connected else {
            message = "A aguardar ligação pelo Tor…"
            return
        }
        if mode == .off || current.state == .deleting {
            try await perform(XauPushCommand(op: "ntf_disable"), engine: engine, ticket: ticket)
            guard mode != .off, status?.state == .off else { return }
            registeredDevice = nil
        }
        guard let device else { return }
        if registeredDevice != device || status?.mode != mode || status?.state == .off {
            try await perform(XauPushCommand(op: "ntf_register", mode: mode, device: device, provider: config.provider),
                              engine: engine, ticket: ticket)
            guard device == self.device else { return }
            registeredDevice = device
        }
        if let challenge = verification.current(), status?.state == .verifying {
            // The engine authenticates this envelope against the opted-in
            // profile and current device before any TVFY can leave via Tor.
            do {
                try await perform(XauPushCommand(op: "ntf_verify", device: device, nonce: challenge.nonce,
                                                verification: challenge.verification), engine: engine, ticket: ticket)
            } catch let failure as PairedFailure where failure == .refused || failure == .invalid {
                verification.consume(challenge)
                throw failure
            }
            verification.consume(challenge)
        }
        if status?.state == .active { verification = XauPendingVerification() }
    }

    @discardableResult
    private func perform(_ command: XauPushCommand, engine: PairedEngine, ticket: UUID,
                         contact: PairedEngine? = nil, permit: ProfilePermit? = nil) async throws -> Bool {
        try check(ticket)
        // A failed exchange may already have advanced the durable state.
        let (snapshot, failure, confirmed) = try await lane.run { () -> (XauPushStatus, PairedFailure?, Bool) in
            var failure: PairedFailure?
            var confirmed = false
            try permit?.check()
            do { confirmed = try engine.push(command, with: contact) }
            catch { failure = (error as? PairedFailure) ?? .uncertain }
            return (try engine.pushStatus(), failure, confirmed)
        }
        try check(ticket)
        try permit?.check()
        status = snapshot
        if let failure { throw failure }
        return confirmed
    }

    private func resetContacts() {
        contactTimer?.cancel()
        contactTimer = nil
        contactRetries = XauPushRetries()
        contactPermit.revoke()
        contactPermit = ProfilePermit()
        delivery?.cancel()
        delivery = nil
        contacts?.cancel()
        contacts = nil
        receivedChanges = false
        synchronized.removeAll()
        contactIssue = false
    }

    /// Successful token deletion already removes all server subscriptions.
    /// Clear the per-queue notifiers separately, without blocking the switch.
    func contactsChanged() {
        deliver()
        guard !busy, foreground, let owner, let directory, directory.groups.connected,
              let status, status.available else { return }
        let instant: Bool
        switch mode {
        case .instant where status.mode == .instant && status.state == .active &&
            device != nil && registeredDevice == device && !denied:
            instant = true
        case .periodic where status.mode == .periodic, .off where status.state == .off:
            instant = false
        default: return
        }
        if contacts != nil { receivedChanges = true; return }
        let permit = contactPermit
        let ticket = generation
        contacts = Task { @MainActor in
            defer { if permit === contactPermit { contacts = nil } }
            guard let root = try? await directory.groups.notificationEngine(for: owner, create: false) else {
                if permit === contactPermit { contactIssue = true; retryContacts() }
                return
            }
            repeat {
                receivedChanges = false
                var failed = false
                for chat in directory.notificationContacts(for: owner) {
                    guard !Task.isCancelled, ticket == generation, !busy, foreground, directory.groups.connected
                    else { return }
                    guard let target = chat.notificationContact(for: owner) else { continue }
                    let enabled = instant && target.audible
                    let identity = target.engine.identity
                    if synchronized[identity] == enabled { continue }
                    do {
                        let command = XauPushCommand(op: "ntf_contact", enabled: enabled)
                        if try await perform(command, engine: root, ticket: ticket, contact: target.engine, permit: permit) {
                            synchronized[identity] = enabled
                        } else {
                            synchronized[identity] = nil
                            failed = true
                        }
                    } catch is CancellationError {
                        return
                    } catch {
                        guard permit === contactPermit else { return }
                        synchronized[identity] = nil
                        failed = true
                    }
                }
                guard permit === contactPermit else { return }
                contactIssue = failed
                if failed { retryContacts() }
                else {
                    contactTimer?.cancel()
                    contactTimer = nil
                    contactRetries = XauPushRetries()
                }
            } while receivedChanges && !Task.isCancelled
        }
    }

    func receive(_ event: XauPushEvent) {
        switch event {
        case .verification(let challenge):
            verify(challenge)
        case .notice(let encrypted):
            // Before unlock no owner, handle or plain APNs content is kept.
            guard !unlocked || mode == .instant else { return }
            inbox.append(encrypted)
            deliver()
        case .checkMessages:
            // This signal has no contact identity. Only accelerate the usual
            // foreground check if the current account opted in.
            guard canReceive, let directory, let owner else { return }
            for chat in directory.notificationContacts(for: owner) {
                chat.wakeInbox(for: owner, permit: contactPermit)
            }
        }
    }

    private var canReceive: Bool {
        guard !busy, foreground, !denied, mode != .off, let status, status.available, status.state == .active,
              status.mode == mode, let device, registeredDevice == device, let intent = profile?.pushIntent,
              directory?.access?.pushIntent(mode) == intent else { return false }
        return true
    }

    private func deliver() {
        guard !busy, delivery == nil, !inbox.envelopes.isEmpty, canReceive, mode == .instant,
              let owner, let directory, directory.groups.connected else { return }
        let permit = contactPermit
        let ticket = generation
        delivery = Task { @MainActor in
            defer { if permit === contactPermit { delivery = nil } }
            guard let root = try? await directory.groups.notificationEngine(for: owner, create: false) else { return }
            while let notice = inbox.envelopes.first {
                guard ticket == generation, !Task.isCancelled, !busy, canReceive, mode == .instant else { return }
                let candidates = directory.notificationContacts(for: owner).compactMap { chat -> PairedEngine? in
                    guard let target = chat.notificationContact(for: owner), target.audible else { return nil }
                    return target.engine
                }
                guard !candidates.isEmpty else { return }
                do {
                    let matches = try await lane.run {
                        try permit.check()
                        return try root.notice(notice, candidates: candidates)
                    }
                    try check(ticket)
                    try permit.check()
                    guard canReceive, mode == .instant else { return }
                    inbox.consume(notice)
                    if matches.isEmpty { continue }
                    for chat in directory.notificationContacts(for: owner) {
                        chat.wakeInbox(for: owner, permit: permit, matching: matches)
                    }
                } catch {
                    guard permit === contactPermit, !Task.isCancelled,
                          let issue = error as? PairedFailure, issue == .invalid || issue == .refused else { return }
                    // A stale or unrelated encrypted notice cannot block later deliveries.
                    inbox.consume(notice)
                }
            }
        }
    }
}
