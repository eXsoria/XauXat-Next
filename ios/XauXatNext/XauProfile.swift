import Combine
import CryptoKit
import Foundation
import Security
import UIKit

@MainActor
final class XauProfile: ObservableObject {
    enum Stage { case checking, create, unlock, approve, unavailable }
    @Published private(set) var stage: Stage = .checking
    @Published private(set) var name: String?
    @Published private(set) var publication: ProfilePublication?
    @Published private var chatTheme: ConversationTheme?
    @Published private(set) var profileNeedsAttention = false
    var needsPreviousName: Bool { publication?.awaitingPreviousName.isEmpty == false }
    @Published private(set) var busy = false
    @Published private(set) var pinStatus: PINStatus = .ready
    @Published private var biometricID: UUID?
    @Published private(set) var hasAlternate = false
    @Published private(set) var duressEnabled = false
    @Published private(set) var alternatePaused = false
    @Published private(set) var alternateStatus: PINStatus = .ready
    @Published private(set) var identityCount = 0
    @Published private(set) var savedTransfer: XauBackupReceipt?
    @Published private(set) var transferring = false
    @Published private(set) var transferPending = false
    /// This install already produced a transfer code. The old iPhone may
    /// have been deactivated with it, so the way to finish must stay open.
    @Published private(set) var transferEnrolled = false

    /// Whether the welcome screen shows the restore instead of onboarding.
    static func resumesTransfer(pending: Bool, enrolled: Bool, declined: Bool) -> Bool {
        pending || (enrolled && !declined)
    }
    var isProtectedIdentity: Bool { settingsSession?.grant != nil }
    var identityGeneration: UUID { generation }
    var allowsExternalInbox: Bool { settingsSession?.scope == .primary && !isProtectedIdentity && !duressEnabled }
    var isAlternate: Bool { settingsSession?.scope == .alternate }
    var canCreateAlternate: Bool {
        settingsSession?.scope == .primary && !hasAlternate && !biometricsEnabled
            && PersonalVault.Plan.current == .plus
    }
    var biometricsEnabled: Bool { biometricID != nil }
    var canUseBiometrics: Bool {
        stage == .unlock && name == nil && biometricsEnabled && pinStatus == .ready && !busy
    }
    private var automaticUnlock = true
    private var request: (any AppBiometricRequest)?
    private var newRequest: () -> any AppBiometricRequest = { DeviceBiometrics() }
    private var foreground: @MainActor () -> Bool = {
        UIApplication.shared.applicationState == .active && UIApplication.shared.isProtectedDataAvailable
    }
    @Published var warning: String?
    private(set) var slotID: UUID?
    @Published private(set) var archive = ConversationArchive()
    private var archiveManager: (id: UUID, session: Session)?
    private var generation = UUID()
    private var approval: Approval?
    private var pending: Session?
    private var settingsSession: Session?
    var pushIntent: XauPushIntent? { settingsSession?.user.notifications }
    var otherIdentitiesUsePush: Bool {
        settingsSession?.identities?.visible.contains {
            $0.id != slotID && ($0.user.notifications?.mode ?? .off) != .off
        } == true
    }
    var sharingEnabled: Bool { settingsSession?.user.sharing == true }
    private var photoFile: ProfilePhotoFile?
    private(set) var expressions: XauExpressionScope?
    private var profilePermit = ProfilePermit()
    private var credentialPermit = ProfilePermit()
    private var pinChange: (id: UUID, verified: Session, other: Session?)?
    private let store: ProfileStore

    init() { store = ProfileStore() }

    #if DEBUG
    init(testProfile id: UUID, biometrics: @escaping () -> any AppBiometricRequest = { DeviceBiometrics() },
         foreground: @escaping @MainActor () -> Bool = { true }) {
        store = ProfileStore(account: "test-\(id.uuidString)")
        newRequest = biometrics
        self.foreground = foreground
    }
    #endif

    func lock(automatic: Bool = true) {
        generation = UUID()
        // Duplicate lifecycle notifications for an already locked profile
        // cannot undo a manual lock or a cancelled prompt. Only access to a
        // newly authenticated profile can arm automatic opening again.
        automaticUnlock = automatic && (name != nil || automaticUnlock) && request == nil && !busy
        request?.cancel()
        request = nil
        profilePermit.revoke()
        profilePermit = ProfilePermit()
        credentialPermit.revoke()
        credentialPermit = ProfilePermit()
        pinChange = nil
        profileNeedsAttention = false
        archiveManager = nil
        pending = nil
        settingsSession = nil
        hasAlternate = false
        duressEnabled = false
        savedTransfer = nil
        identityCount = 0
        alternatePaused = false
        alternateStatus = .ready
        photoFile = nil
        chatTheme = nil
        expressions = nil
        publication = nil
        approval = nil
        slotID = nil
        archive = ConversationArchive()
        if name != nil || stage == .approve { stage = .unlock }
        name = nil
        warning = nil
    }

    func isApproved(_ access: PairedAccess) -> Bool {
        name != nil && approval == Approval(access)
    }

    func load() async {
        guard stage == .checking || stage == .unavailable else { return }
        do {
            if let state = try await store.pinStatus() {
                pinStatus = state.status
                biometricID = state.biometricID
                stage = .unlock
            } else {
                transferPending = try await store.transferPending()
                transferEnrolled = try await store.transferEnrolled()
                stage = .create
            }
        } catch { stage = .unavailable }
    }

    // The visible challenge owns this task. Refresh the Keychain on entry,
    // return from suspension and expiry. Only the countdown ticks in memory.
    func watchPIN(alternateGrant: UUID? = nil) async {
        let current = generation
        let scope = alternateGrant == nil ? settingsSession?.scope : .alternate
        func valid() -> Bool {
            !Task.isCancelled && current == generation && !busy
                && (alternateGrant == nil || pinChange?.id == alternateGrant)
        }
        func update(_ status: PINStatus) {
            if alternateGrant == nil { pinStatus = status }
            else { alternateStatus = status }
        }
        while valid() {
            do {
                guard let state = try await store.pinStatus(for: scope) else {
                    throw ProfileIssue.storage
                }
                guard valid() else { return }
                update(state.status)
                if alternateGrant == nil { biometricID = state.biometricID }
                guard let delay = state.delay else { return }
                while valid() {
                    let remaining = delay.remaining(at: .now)
                    if remaining <= 0 { break }
                    update(.waiting(Int(ceil(remaining))))
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                }
            } catch {
                guard valid() else { return }
                if name == nil { stage = .unavailable }
                return
            }
        }
    }

    func submit(displayName: String, pin: String, access: PairedAccess?, agreed: Bool,
                notifications: XauPushMode = .off) async {
        await authenticate(displayName: displayName, pin: pin, access: access, agreed: agreed,
                           using: nil, notifications: notifications)
    }

    func biometricUnlock(access: PairedAccess?, automatic: Bool) async {
        guard canUseBiometrics, !automatic || automaticUnlock, foreground(), !Task.isCancelled,
              let id = biometricID else { return }
        automaticUnlock = false
        await authenticate(displayName: "", pin: "", access: access, agreed: false, using: id)
    }

    private func authenticate(displayName: String, pin: String, access: PairedAccess?, agreed: Bool,
                              using biometric: UUID?, notifications: XauPushMode = .off) async {
        guard !busy else { return }
        savedTransfer = nil
        busy = true
        defer { finishRequest() }
        let current = generation
        let requested = access.map(Approval.init)
        do {
            let session: Session
            switch stage {
            case .create:
                guard !transferPending, PairedConversation.validName(displayName), access == nil || agreed else { return }
                let intent = notifications == .off ? nil : access?.pushIntent(notifications)
                session = try await store.create(name: displayName, pin: pin, approval: requested, notifications: intent)
            case .unlock:
                automaticUnlock = false
                if let biometric {
                    let prompt = newRequest()
                    request = prompt
                    try await verify(prompt, reason: "Desbloquear o XauXat", generation: current)
                    session = try await store.biometricUnlock(biometric, using: prompt)
                    guard foreground() else { return }
                } else {
                    guard foreground(), !Task.isCancelled else { return }
                    session = try await store.unlock(pin, appUnlock: credentialPermit)
                }
            case .approve:
                guard let pending, agreed, let requested else { return }
                session = try await store.approve(pending, approval: requested)
            default:
                return
            }
            guard generation == current, !Task.isCancelled else {
                stage = .unlock
                return
            }
            pinStatus = .ready
            if let receipt = session.transferred {
                savedTransfer = receipt
                biometricID = nil
                stage = .unlock
                return
            }
            biometricID = session.biometric?.id
            if let requested, session.user.approval != requested {
                pending = session
                stage = .approve
                return
            }
            let file = ProfilePhotoFile(account: session.user.slotID, key: session.key, salt: session.salt)
            // A damaged optional file must not lock the account or silently
            // propagate a photo removal to all existing contacts.
            let permit = profilePermit
            let loaded = try? await store.readPhoto(file, name: session.user.name)
            let theme = try? await store.readTheme(session, permit: permit)
            guard generation == current, !Task.isCancelled else {
                stage = .unlock
                return
            }
            present(session, file: file, loaded: loaded, theme: theme)
        } catch AppBiometricError.cancelled {
            return
        } catch {
            guard generation == current, !Task.isCancelled else { return }
            if case let ProfileIssue.denied(status) = error {
                pinStatus = status
            } else if biometric != nil {
                warning = "Não foi possível usar a biometria. Introduz o PIN da aplicação. Podes voltar a configurar a biometria nas Definições."
            } else {
                warning = (error as? ProfileIssue)?.message ?? ProfileIssue.storage.message
            }
        }
    }

    private func present(_ session: Session, file: ProfilePhotoFile, loaded: ProfilePublication?,
                         theme: ConversationTheme?) {
        pending = nil
        approval = session.user.approval
        settingsSession = session
        hasAlternate = session.paired
        duressEnabled = session.duressEnabled
        alternatePaused = session.paused
        identityCount = session.identities?.visible.count ?? 1
        archive = session.user.archive ?? ConversationArchive()
        slotID = session.user.slotID
        photoFile = file
        chatTheme = theme
        expressions = XauExpressionScope(owner: session.user.slotID, key: session.key,
                                         salt: session.salt, permit: profilePermit)
        publication = loaded
        // Legacy profiles have only the initial name in the PIN item.
        // A confirmed edit and its delivery progress live in one seal.
        name = loaded?.name ?? session.user.name
    }

    func theme(for owner: UUID) -> ConversationTheme? {
        guard owner == slotID, name != nil, !transferring else { return nil }
        return chatTheme
    }

    func reloadTheme(owner: UUID, ticket: UUID) async {
        guard owner == slotID, ticket == generation, !busy, foreground(), chatTheme == nil,
              let session = settingsSession, session.user.slotID == owner else { return }
        let value = try? await store.readTheme(session, permit: profilePermit)
        guard !Task.isCancelled, owner == slotID, ticket == generation, foreground(), chatTheme == nil else { return }
        chatTheme = value
    }

    func saveTheme(_ value: ConversationTheme, replacing original: ConversationTheme,
                   owner: UUID, ticket: UUID) async throws {
        guard !busy, foreground(), !Task.isCancelled, ticket == generation, theme(for: owner) == original,
              let session = settingsSession, session.user.slotID == owner else { throw CancellationError() }
        busy = true
        defer { busy = false }
        try await store.saveTheme(value, replacing: original, session: session, permit: profilePermit)
        guard ticket == generation, slotID == owner else { throw CancellationError() }
        chatTheme = value
    }

    func choosePush(_ intent: XauPushIntent, owner: UUID) async throws {
        guard foreground(), slotID == owner, name != nil, let session = settingsSession,
              allowsExternalInbox else { throw ProfileIssue.storage }
        let current = generation
        let updated = try await store.updatePush(session, to: intent, permit: profilePermit)
        guard current == generation, slotID == owner else { throw ProfileIssue.storage }
        settingsSession?.user.notifications = updated.user.notifications
    }

    func shareInbox(for owner: UUID, enabled: Bool, existing: XauShareInbox?) async throws -> XauShareInbox? {
        guard foreground(), slotID == owner, name != nil, XauShareInbox.isConfigured,
              let session = settingsSession, allowsExternalInbox else { throw ProfileIssue.storage }
        let current = generation
        if enabled, sharingEnabled, let existing { return existing }
        let inbox = try await store.configureSharing(session, enabled: enabled, existing: existing, permit: profilePermit)
        guard current == generation, slotID == owner else {
            inbox?.revoke()
            throw CancellationError()
        }
        settingsSession?.user.sharing = enabled
        return inbox
    }

    func prepareProfile(name updated: String, photo: ProfilePhoto?, recipients: Set<DirectIdentity>?,
                        removeUnreadable: Bool = false, previousSharedName: String? = nil,
                        details: ProfileDetails? = nil) -> ProfileEdit? {
        guard !busy, let name, let slotID, let recipients, photoFile?.account == slotID else { return nil }
        let edit = ProfileEdit(session: generation, account: slotID, previousName: name, current: publication,
                               name: updated, photo: photo, recipients: recipients, removeUnreadable: removeUnreadable,
                               confirmPhotoAgain: profileNeedsAttention && publication != nil,
                               previousSharedName: previousSharedName,
                               details: details ?? publication?.details ?? ProfileDetails())
        return edit.valid ? edit : nil
    }

    func saveProfile(_ edit: ProfileEdit, recipients: Set<DirectIdentity>?) async -> Bool {
        guard !busy, let photoFile, photoFile.account == slotID, !Task.isCancelled,
              edit.authorized(session: generation, owner: slotID, previous: name,
                              publication: publication, destinations: recipients) else { return false }
        busy = true
        defer { busy = false }
        do {
            let saved = try await store.saveProfile(edit, to: photoFile, permit: profilePermit)
            guard generation == edit.session, slotID == edit.account else { return false }
            profileNeedsAttention = false
            publication = saved
            name = saved.name
            return true
        } catch { return false }
    }

    func deliverProfile(to engine: PairedEngine, owner: UUID, revision: UUID,
                        legacy: Bool) async throws -> ProfileDelivery.Outcome {
        guard !busy else { return .retry }
        guard slotID == owner, let photoFile, photoFile.account == owner, let publication,
              publication.account == owner, publication.revision == revision,
              publication.destinations.contains(engine.identity) else { return .complete }
        let start = generation
        let result = try await store.deliverProfile(to: engine, revision: revision, legacy: legacy,
                                                    file: photoFile, permit: profilePermit)
        guard start == generation, slotID == owner, self.publication?.revision == revision else {
            return .complete
        }
        if result == .attention { profileNeedsAttention = true }
        if result == .previousName, var latest = self.publication {
            latest.awaitingPreviousName.insert(engine.identity)
            self.publication = latest
        }
        if result == .complete { finished([engine.identity], revision: revision) }
        return result
    }

    private func finished(_ identities: Set<DirectIdentity>, revision: UUID) {
        guard var current = publication, current.revision == revision else { return }
        current.destinations.subtract(identities)
        current.awaitingPreviousName.subtract(identities)
        if current.destinations.isEmpty { profileNeedsAttention = false }
        publication = current
    }

    func discardProfile(_ retired: Set<DirectIdentity>, revision: UUID) async {
        guard let photoFile, slotID == photoFile.account, let publication,
              publication.revision == revision, !publication.destinations.isDisjoint(with: retired) else { return }
        let start = generation
        do {
            try await store.discardProfile(retired, revision: revision, file: photoFile, permit: profilePermit)
            if start == generation { finished(retired, revision: revision) }
        } catch {
            if start == generation, self.publication?.revision == revision { profileNeedsAttention = true }
        }
    }
}

extension XauProfile {
    private func finishRequest() {
        request?.cancel()
        request = nil
        busy = false
    }

    private func verify(_ prompt: any AppBiometricRequest, reason: String, generation start: UUID) async throws {
        try await withTaskCancellationHandler {
            try await prompt.verify(reason)
        } onCancel: { prompt.cancel() }
        // The system dialog can briefly leave the scene inactive after success.
        // A trip to the background changes generation and invalidates the grant.
        for _ in 0..<40 {
            guard start == generation, !Task.isCancelled else { throw AppBiometricError.cancelled }
            if foreground() { return }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        throw AppBiometricError.cancelled
    }

    func beginPINChange(_ pin: String, owner: UUID) async throws -> UUID {
        guard foreground(), !busy, settingsSession?.scope == .primary else { throw ConversationLock.Issue.unavailable }
        pinChange = nil
        let session = try await authenticateOwner(pin, owner: owner)
        guard !Task.isCancelled, foreground(), session.user.slotID == slotID, session.biometric?.id == biometricID,
              session.login.salt == settingsSession?.login.salt else { throw ConversationLock.Issue.unavailable }
        let id = UUID()
        alternateStatus = .ready
        pinChange = (id, session, nil)
        return id
    }

    func cancelPINChange(_ id: UUID) {
        if pinChange?.id == id {
            pinChange = nil
            alternateStatus = .ready
        }
    }

    func createAlternate(name displayName: String, pin: String, grant: UUID) async -> String? {
        guard let change = pinChange, change.id == grant, change.verified.user.slotID == slotID,
              canCreateAlternate, !busy, foreground(), !Task.isCancelled,
              PairedConversation.validName(displayName) else { return ProfileIssue.storage.message }
        pinChange = nil
        let current = generation
        busy = true
        defer { finishRequest() }
        do {
            try await store.createAlternate(verified: change.verified, name: displayName, pin: pin,
                                            permit: credentialPermit)
            guard current == generation else { return nil }
            settingsSession?.paired = true
            hasAlternate = true
            return nil
        } catch ProfileIssue.samePIN {
            return "Escolhe um PIN diferente do PIN da aplicação."
        } catch {
            return "Não foi possível criar o perfil. Tenta novamente."
        }
    }

    enum AlternateChange: Sendable { case pause, resume, pin(String) }

    /// Management is always initiated by the authenticated primary owner.
    /// The second proof never switches the visible account or starts a queue.
    func confirmAlternatePIN(_ pin: String, grant: UUID) async throws {
        guard let change = pinChange, change.id == grant, change.other == nil,
              change.verified.user.slotID == slotID, change.verified.scope == .primary,
              hasAlternate, !isAlternate, name != nil, !busy, foreground(), !Task.isCancelled else {
            throw ConversationLock.Issue.unavailable
        }
        let current = generation
        busy = true
        defer { finishRequest() }
        do {
            let other = try await store.confirmAlternate(pin, owner: change.verified, permit: credentialPermit)
            guard current == generation, !Task.isCancelled, foreground(), pinChange?.id == grant,
                  slotID == change.verified.user.slotID, other.user.slotID != slotID else {
                throw ConversationLock.Issue.unavailable
            }
            pinChange?.other = other
            alternateStatus = .ready
        } catch {
            if current == generation, pinChange?.id == grant, case let ProfileIssue.denied(status) = error {
                alternateStatus = status
                throw ConversationLock.Issue.denied(status)
            }
            throw ConversationLock.Issue.unavailable
        }
    }

    func manageAlternate(_ action: AlternateChange, grant: UUID) async -> String? {
        guard let change = pinChange, change.id == grant, change.verified.user.slotID == slotID,
              hasAlternate, !isAlternate, name != nil, !busy, foreground(), !Task.isCancelled else {
            return ProfileIssue.storage.message
        }
        pinChange = nil
        alternateStatus = .ready
        let current = generation
        busy = true
        defer { finishRequest() }
        do {
            let paused = try await store.manageAlternate(action, owner: change.verified,
                                                         other: change.other, permit: credentialPermit)
            guard current == generation else { return nil }
            settingsSession?.paused = paused
            alternatePaused = paused
            return nil
        } catch ProfileIssue.samePIN {
            return "Escolhe um novo PIN diferente dos dois códigos atuais."
        } catch {
            return "Não foi possível atualizar o perfil de disfarce. Tenta novamente."
        }
    }

    func changePIN(_ next: String, grant: UUID) async -> String? {
        guard let change = pinChange, change.id == grant, change.verified.user.slotID == slotID,
              name != nil, !busy, foreground(), !Task.isCancelled else { return ProfileIssue.storage.message }
        pinChange = nil
        let current = generation
        let permit = credentialPermit
        busy = true
        defer { finishRequest() }
        do {
            if change.verified.biometric != nil {
                let prompt = newRequest()
                request = prompt
                try await verify(prompt, reason: "Confirmar a alteração do PIN do XauXat", generation: current)
            }
            guard current == generation, foreground(), !Task.isCancelled else { throw CancellationError() }
            let updated = try await store.changePIN(change.verified, to: next, using: request, permit: permit)
            guard current == generation else { return nil }
            credentialPermit.revoke()
            credentialPermit = ProfilePermit()
            archiveManager = nil
            settingsSession = updated
            biometricID = updated.biometric?.id
            pinStatus = .ready
            return nil
        } catch ProfileIssue.samePIN {
            return ProfileIssue.samePIN.message
        } catch AppBiometricError.cancelled {
            return "Autenticação cancelada. O PIN não foi alterado."
        } catch is AppBiometricError {
            return "Não foi possível confirmar a biometria. Podes escolher o modo PIN e voltar a tentar."
        } catch {
            return "Não foi possível alterar o PIN. Tenta novamente."
        }
    }

    // Both changes require a fresh app PIN, including when biometrics have
    // become unavailable. Never grant management of the archive this way.
    func changeBiometrics(enabled: Bool, pin: String) async -> String? {
        guard let owner = slotID, name != nil, !busy, foreground(), !Task.isCancelled, !hasAlternate,
              settingsSession?.scope == .primary,
              enabled != biometricsEnabled else { return ProfileIssue.storage.message }
        let current = generation
        busy = true
        defer { finishRequest() }
        do {
            let verified = try await store.unlock(pin, for: .primary, grant: settingsSession?.grant)
            guard generation == current, !Task.isCancelled, foreground(),
                  verified.user.slotID == owner, verified.biometric?.id == biometricID else {
                return ProfileIssue.storage.message
            }
            pinStatus = .ready
            let prompt = newRequest()
            request = prompt
            if enabled {
                try await verify(prompt, reason: "Ativar o desbloqueio do XauXat", generation: current)
            }
            let id = try await store.changeBiometrics(verified, enabled: enabled, using: prompt)
            guard generation == current else { return ProfileIssue.storage.message }
            biometricID = id
            return nil
        } catch {
            if generation == current, case let ProfileIssue.denied(status) = error {
                pinStatus = status
                return status.message
            }
            if case AppBiometricError.cancelled = error { return "Autenticação cancelada." }
            if error is AppBiometricError { return "Biometria indisponível. Confirma a configuração do iPhone." }
            return ProfileIssue.storage.message
        }
    }
}

extension XauProfile {
    func identities(owner: UUID, password: String? = nil) async throws -> [XauIdentityPreview] {
        guard name != nil, let session = settingsSession, slotID == owner, foreground(), !busy else {
            throw XauIdentityIssue.unavailable
        }
        let current = generation
        let result = try await store.previews(session, password: password, permit: profilePermit)
        guard generation == current, slotID == owner, foreground(), !Task.isCancelled, !busy else {
            throw CancellationError()
        }
        return result
    }

    /// Keep the previous identity intact until a durable selection succeeds.
    /// Revoke all pending grants and close its engines before publishing the
    /// new slot, including when a hidden identity becomes visible again.
    func chooseIdentity(_ choice: XauIdentityChoice, owner: UUID, pin: String = "",
                        initialPhoto: ProfilePhoto? = nil,
                        access: PairedAccess?, disconnect: @MainActor () -> Void) async throws {
        guard !busy, foreground(), !Task.isCancelled, slotID == owner, name != nil,
              let session = settingsSession, session.user.slotID == owner else {
            throw XauIdentityIssue.unavailable
        }
        let current = generation
        let askPIN = choice.requiresPIN || pinStatus != .ready
        let verified = askPIN ? try await authenticateOwner(pin, owner: owner) : session
        guard current == generation, owner == slotID, foreground(), !Task.isCancelled, !busy else {
            throw CancellationError()
        }
        busy = true
        defer { busy = false }
        let permit = profilePermit
        let next = try await store.choose(choice, from: verified, permit: credentialPermit, initialPhoto: initialPhoto)
        let file = ProfilePhotoFile(account: next.user.slotID, key: next.key, salt: next.salt)
        let loaded = try? await store.readPhoto(file, name: next.user.name)
        let theme = try? await store.readTheme(next, permit: permit)
        guard current == generation, owner == slotID else { throw CancellationError() }
        guard foreground(), !Task.isCancelled else {
            disconnect()
            lock(automatic: false)
            throw CancellationError()
        }
        let needsApproval = access.map { next.user.approval != Approval($0) } ?? false
        if next.user.slotID != owner || next.grant?.id != session.grant?.id || needsApproval {
            disconnect()
            lock(automatic: false)
        }
        if needsApproval {
            pending = next
            stage = .approve
            return
        }
        present(next, file: file, loaded: loaded, theme: theme)
    }
}

extension XauProfile {
    func transferCode() async throws -> UUID {
        guard stage == .create, !busy, foreground() else { throw XauBackupIssue.unavailable }
        let current = generation
        let code = try await store.transferCode()
        guard current == generation, stage == .create, foreground(), !Task.isCancelled else {
            throw CancellationError()
        }
        return code
    }

    func transfer(owner: UUID, pin: String, code: UUID, directory: XauConversations) async throws {
        guard !duressEnabled else { throw XauBackupIssue.duress }
        guard allowsExternalInbox, foreground(), slotID == owner, !busy,
              !alternatePaused, let session = settingsSession else { throw XauBackupIssue.unavailable }
        let current = generation
        let verified: Session
        do { verified = try await authenticateOwner(pin, owner: owner) }
        catch ConversationLock.Issue.denied(let status) { throw XauTransferDenial(status: status) }
        guard current == generation, owner == slotID, foreground(), !busy, !Task.isCancelled else {
            throw CancellationError()
        }
        busy = true
        transferring = true
        defer { busy = false; transferring = false }
        directory.lock()
        profilePermit.revoke()
        profilePermit = ProfilePermit()
        credentialPermit.revoke()
        credentialPermit = ProfilePermit()
        do {
            let receipt = try await store.export(verified, code: code, permit: credentialPermit)
            // After the Keychain commit, backgrounding can only hide this
            // screen. The next PIN unlock will recover the same receipt.
            guard current == generation else { return }
            lock(automatic: false)
            biometricID = nil
            if foreground() { savedTransfer = receipt }
        } catch {
            if current == generation, slotID == owner {
                expressions = XauExpressionScope(owner: owner, key: session.key,
                                                salt: session.salt, permit: profilePermit)
                transferring = false
                if foreground() {
                    Task { @MainActor in await directory.activate(self) }
                } else { lock(automatic: false) }
            }
            throw error
        }
    }

    func restoreTransfer(from url: URL?, pin: String) async throws {
        guard stage == .create, !busy, foreground(), !Task.isCancelled else { throw XauBackupIssue.unavailable }
        busy = true
        defer { busy = false }
        do {
            try await store.restore(from: url, pin: pin, permit: credentialPermit)
            lock(automatic: false)
            transferPending = false
            transferEnrolled = false
            biometricID = nil
            pinStatus = .ready
            stage = .unlock
        } catch {
            do { transferPending = try await store.transferPending() }
            catch { stage = .unavailable }
            throw error
        }
    }
}

private extension ProfileStore {
    typealias TransferKeys = XauBackupKeychain

    func transferPending() throws -> Bool {
        guard account == "primary" else { return false }
        return try TransferKeys.receiver()?.receipt != nil
    }

    func transferEnrolled() throws -> Bool {
        guard account == "primary" else { return false }
        return try TransferKeys.receiver() != nil
    }

    func transferCode() throws -> UUID {
        guard account == "primary", try accounts() == nil else { throw XauBackupIssue.occupied }
        guard try !transferPending() else { throw XauBackupIssue.interrupted }
        let disk = try XauBackupDisk()
        try checkDestination(disk)
        try disk.space(0)
        return try TransferKeys.enroll()
    }

    private func checkDestination(_ disk: XauBackupDisk) throws {
        try disk.checkEmptyDestination()
        for service in XauBackupPackage.Service.allCases {
            guard try TransferKeys.metadata(service).isEmpty else { throw XauBackupIssue.occupied }
        }
    }

    func export(_ verified: Session, code: UUID, permit: ProfilePermit) throws -> XauBackupReceipt {
        try permit.check()
        guard account == "primary", verified.scope == .primary, verified.grant == nil,
              var original = try accounts(), original.transfer == nil else { throw XauBackupIssue.unavailable }
        guard original.duress == nil, original.retirement == nil else { throw XauBackupIssue.duress }
        guard !original.paused else { throw XauBackupIssue.pause }
        var copy = try latest(verified)
        try copy.user.prepareTransfer()
        try copy.identities?.makePortable()
        copy.biometric = nil
        let ids = copy.identities?.ids ?? [copy.user.slotID]
        let portable = ProfileAccounts(primary: try record(copy))
        let disk = try XauBackupDisk()
        defer { withExtendedLifetime(disk) {} }
        let package = try XauBackupInventory.capture(owners: ids, paired: original.paired,
                                                    profile: JSONEncoder().encode(portable), disk: disk)
        try permit.check()
        let data = try XauBackupSeal.seal(package, code: code)
        try disk.space(data.count)
        guard try XauBackupSeal.open(data, code: code) == package else { throw XauBackupIssue.incomplete }
        try permit.check()
        try Task.checkCancellation()
        let receipt = try disk.stage(data, id: package.id)
        guard try accounts() == original else { throw XauBackupIssue.interrupted }
        try permit.check()
        try Task.checkCancellation()
        original.transfer = receipt
        try saveAccounts(original)
        return receipt
    }

    private func verify(_ profile: ProfileAccounts, owners: [UUID], pin: String,
                        receiver: TransferKeys.Receiver) throws {
        guard !profile.paired, profile.transfer == nil, !profile.paused, profile.primary.lock.biometric == nil,
              profile.primary.lock.attempts == 0 else { throw XauBackupIssue.invalid }
        var throttle = receiver.throttle ?? ProfilePINRecord(salt: profile.primary.lock.salt, sealed: Data())
        guard throttle.valid else { throw XauBackupIssue.unavailable }
        let status = throttle.status(at: .now)
        let pending = throttle.reserve(at: .now)
        var reserved = receiver
        reserved.throttle = throttle
        try TransferKeys.replace(receiver, with: reserved)
        guard let pending else { throw XauTransferDenial(status: status) }
        let key = try Self.derive(pin, salt: profile.primary.lock.salt)
        let session: Session
        do { session = try open(profile.primary, key: key, scope: .primary, paired: false, denied: pending) }
        catch ProfileIssue.denied(let failure) { throw XauTransferDenial(status: failure) }
        var success = reserved
        success.throttle = nil
        try TransferKeys.replace(reserved, with: success)
        let profiles = session.identities?.visible ?? [session.entry]
        guard session.identities?.hasProtected != true, owners == profiles.map(\.id),
              profiles.allSatisfy({ $0.valid && $0.user.approval == nil &&
                  $0.user.sharing == nil && $0.user.notifications == nil }) else { throw XauBackupIssue.invalid }
    }

    func restore(from file: URL?, pin: String, permit: ProfilePermit) throws {
        guard account == "primary", try accounts() == nil, var target = try TransferKeys.receiver() else {
            throw XauBackupIssue.occupied
        }
        try permit.check()
        let disk = try XauBackupDisk()
        let resume = target.receipt != nil
        let data: Data
        if let receipt = target.receipt {
            data = try disk.read(disk.archive(receipt))
        } else {
            guard let file else { throw XauBackupIssue.incomplete }
            data = try disk.pick(file)
        }
        let package = try XauBackupSeal.open(data, code: target.code)
        guard !resume || target.receipt?.id == package.id else { throw XauBackupIssue.interrupted }
        let profile = try JSONDecoder().decode(ProfileAccounts.self, from: package.profile)
        try permit.check()
        try verify(profile, owners: package.owners, pin: pin, receiver: target)
        target.throttle = nil
        try XauBackupInventory.validate(package)
        if !resume { try checkDestination(disk) }
        let missing = try disk.restore(package.files, resume: resume, write: false, permit: permit)
        try TransferKeys.restore(package.credentials, resume: resume, write: false, permit: permit)
        try disk.space(missing + (resume ? 0 : data.count))
        if !resume {
            var inProgress = target
            inProgress.receipt = try disk.stage(data, id: package.id)
            try permit.check()
            try Task.checkCancellation()
            try TransferKeys.replace(target, with: inProgress)
            target = inProgress
        }
        try disk.restore(package.files, resume: resume, write: true, permit: permit)
        try TransferKeys.restore(package.credentials, resume: resume, write: true, permit: permit)
        guard try accounts() == nil, try TransferKeys.receiver() == target else { throw XauBackupIssue.interrupted }
        try permit.check()
        try Task.checkCancellation()
        // SecItemAdd is the publication point. Never replace a live account.
        try saveAccounts(profile, create: true)
        TransferKeys.retireCode()
    }
}

extension XauProfile {
    /// Settings must prove the current primary PIN. Enabling or replacing
    /// also requires the alternate PIN and two matching new PIN entries.
    func setDuress(owner: UUID, primary: String, alternate: String, code: String?,
                   confirmation: String, acknowledged: Bool) async -> String? {
        typealias Issue = XauDuressCredential.Failure
        guard acknowledged, !busy, foreground(), settingsSession?.scope == .primary,
              owner == slotID, name != nil, !Task.isCancelled else { return Issue.unavailable.message }
        if let code {
            guard code == confirmation, code.utf8.count == 6 else { return "Os PINs de coação não coincidem." }
            guard hasAlternate, !alternatePaused else { return Issue.alternate.message }
        } else if !duressEnabled { return Issue.unavailable.message }
        let current = generation
        do {
            let main = try await authenticateOwner(primary, owner: owner)
            guard current == generation, !busy, foreground(), !Task.isCancelled else {
                return Issue.unavailable.message
            }
            busy = true
            defer { busy = false }
            let result = try await store.setDuress(owner: main, alternate: alternate, code: code,
                                                   permit: credentialPermit)
            guard generation == current else { return nil }
            pinChange = nil
            duressEnabled = result
            settingsSession?.duressEnabled = result
            alternateStatus = .ready
            return nil
        } catch ConversationLock.Issue.denied(let status) {
            return status.message ?? Issue.unavailable.message
        } catch ProfileIssue.denied(let status) {
            return "PIN de disfarce. " + (status.message ?? Issue.unavailable.message)
        } catch {
            return (error as? Issue)?.message ?? Issue.unavailable.message
        }
    }
}

private extension ProfileStore {
    typealias Emergency = XauDuressCredential

    func setDuress(owner: Session, alternate: String, code: String?, permit: ProfilePermit) throws -> Bool {
        var stored = try managementState(owner, permit: permit)
        guard stored.transfer == nil, stored.retirement == nil, !stored.paused else {
            throw Emergency.Failure.unavailable
        }
        guard let code else {
            guard stored.duress != nil else { throw Emergency.Failure.unavailable }
            stored.duress = nil
            try permit.check()
            try Task.checkCancellation()
            try saveAccounts(stored)
            return false
        }
        guard XauPlusAccess.current.isAuthorized(for: .duressPIN) else { throw Emergency.Failure.plus }
        let main = try latest(owner)
        guard main.grant == nil, main.identities?.hasProtected != true else { throw Emergency.Failure.protected }
        let profiles = main.identities?.visible ?? [main.entry]
        guard profiles.allSatisfy({ $0.user.sharing != true && ($0.user.notifications?.mode ?? .off) == .off })
        else { throw Emergency.Failure.services }
        let other = try confirmAlternate(alternate, owner: main, permit: permit)
        stored = try managementState(main, permit: permit)
        let ids = profiles.map(\.id)
        guard Set(ids).isDisjoint(with: other.identities?.ids ?? [other.user.slotID]) else {
            throw Emergency.Failure.unavailable
        }
        guard try Self.derive(code, salt: main.login.salt) != main.login.key,
              try Self.derive(code, salt: other.login.salt) != other.login.key else {
            throw Emergency.Failure.identical
        }
        // Prepare the empty alternate now, while the actual alternate PIN
        // is available. It receives a new salt, key and independent owner.
        let salt = Emergency.salt()
        let empty = Session(user: UserProfile(slotID: UUID(), name: other.user.name, approval: other.user.approval),
                            key: try Self.derive(alternate, salt: salt), salt: salt, scope: .alternate, paired: true)
        let emptyItem = try record(empty)
        let checked = try open(emptyItem, key: empty.key, scope: .alternate, paired: true)
        guard checked.user.slotID == empty.user.slotID else { throw Emergency.Failure.unavailable }
        var recovery = Emergency(owners: ids, alternateKey: other.login.key.withUnsafeBytes { Data($0) },
                                 replacement: empty.user.slotID, empty: emptyItem)
        defer { recovery.alternateKey.resetBytes(in: 0..<recovery.alternateKey.count) }
        let gateSalt = Emergency.salt()
        let key = try Self.derive(code, salt: gateSalt)
        let gate = try recovery.seal(using: key, salt: gateSalt, in: stored)
        guard let proof = try Emergency.open(gate, using: key, in: stored),
              proof.owners == ids, proof.empty == emptyItem,
              SymmetricKey(data: proof.alternateKey) == other.login.key,
              try accounts() == stored else { throw Emergency.Failure.unavailable }
        stored.duress = gate
        try permit.check()
        try Task.checkCancellation()
        try saveAccounts(stored)
        return true
    }

    // Called only after a normal, foreground app-unlock challenge and a
    // durable PIN reservation. Ordinary PINs always have priority.
    func promote(_ pin: String, gate: ProfileAccounts.Duress, stored: ProfileAccounts, failure: PINStatus,
                 permit: ProfilePermit) throws -> Session {
        try permit.check()
        guard let other = stored.alternate, stored.duress == gate else { throw ProfileIssue.storage }
        let gateKey = try Self.derive(pin, salt: gate.salt)
        guard var recovery = try Emergency.open(gate, using: gateKey, in: stored) else {
            throw ProfileIssue.denied(failure)
        }
        defer { recovery.alternateKey.resetBytes(in: 0..<recovery.alternateKey.count) }
        // Read today's alternate record, including edits and new identities
        // made since setup. Do not copy a stale snapshot of the alternate.
        var next = try open(other, key: SymmetricKey(data: recovery.alternateKey),
                            scope: .alternate, paired: true)
        let pending = ProfileAccounts.Retirement(owners: recovery.owners,
                                                preserved: next.identities?.ids ?? [next.user.slotID],
                                                replacement: recovery.replacement)
        guard pending.valid else { throw ProfileIssue.storage }
        let salt = Emergency.salt()
        let key = try Self.derive(pin, salt: salt)
        next.changedLogin = .init(key: key, salt: salt)
        next.scope = .primary
        let promoted = try record(next)
        let verified = try open(promoted, key: key, scope: .primary, paired: true)
        guard next.user.slotID == verified.user.slotID, next.key == verified.key,
              next.salt == verified.salt, next.identities?.ids == verified.identities?.ids,
              try accounts() == stored else { throw ProfileIssue.storage }
        var result = ProfileAccounts(primary: promoted, alternate: recovery.empty)
        result.retirement = pending
        try permit.check()
        try Task.checkCancellation()
        // A single Keychain update retires the old login, sets up both
        // working replacements and disarms the one-shot credential.
        try saveAccounts(result)
        try completeRetirement(&result)
        try saveAccounts(result)
        return verified
    }

    func completeRetirement(_ stored: inout ProfileAccounts) throws {
        guard let pending = stored.retirement, pending.valid, stored.duress == nil else {
            throw ProfileIssue.storage
        }
        // Test accounts are never allowed to mutate the application's
        // actual conversation, vault or settings stores.
        if account == "primary" { try XauRetiredProfile.remove(pending) }
        stored.retirement = nil
    }
}

struct Approval: Codable, Equatable, Sendable {
    let version: String
    let build: String
    let source: String
    let terms: String
    let directory: Data

    init(_ access: PairedAccess) {
        version = access.version
        build = access.build
        source = access.source.absoluteString
        terms = access.terms.absoluteString
        directory = Data(SHA256.hash(data: access.config))
    }
}

private enum ProfileIssue: Error {
    case storage, wrong, samePIN, denied(PINStatus)
    var message: String {
        switch self {
        case .storage: return "Não foi possível aceder ao perfil neste dispositivo. Tenta novamente."
        case .wrong: return "PIN incorreto."
        case .samePIN: return "Escolhe um PIN diferente do atual."
        case let .denied(status): return status.message ?? "PIN incorreto."
        }
    }
}

struct UserProfile: Codable, Sendable {
    let slotID: UUID
    let name: String
    var approval: Approval?
    // Missing in older profiles. An unreadable value fails authentication
    // rather than exposing archived conversations as normal contacts.
    var archive: ConversationArchive?
    var notifications: XauPushIntent?
    var sharing: Bool?

    mutating func prepareTransfer() throws {
        guard sharing != true, (notifications?.mode ?? .off) == .off else { throw XauBackupIssue.services }
        approval = nil
        notifications = nil
        sharing = nil
    }
}

private struct Session: Sendable {
    struct Login: Sendable {
        let key: SymmetricKey
        let salt: Data
    }

    var user: UserProfile
    // Photos, expressions, personal vaults and the share inbox must keep the
    // original data material. Only the Keychain account credential rotates.
    let key: SymmetricKey
    let salt: Data
    var biometric: ProfileBiometricBinding?
    var changedLogin: Login?
    var scope: ProfileAccounts.Scope = .primary
    var paired = false
    var paused = false
    var transferred: XauBackupReceipt?
    var duressEnabled = false
    var identities: ProfileIdentities?
    var grant: ProfileIdentities.Grant?
    var entry: RotatedProfile {
        RotatedProfile(user: user, dataKey: key.withUnsafeBytes { Data($0) }, dataSalt: salt)
    }
    var login: Login { changedLogin ?? Login(key: key, salt: salt) }
}

struct RotatedProfile: Codable, Sendable {
    let user: UserProfile
    var dataKey: Data
    let dataSalt: Data
}

// Serialize access and keep Keychain I/O and passcode derivation off the main actor.
private actor ProfileStore {
    private let account: String
    init(account: String = "primary") { self.account = account }

    func readPhoto(_ file: ProfilePhotoFile, name: String) throws -> ProfilePublication {
        try file.read(name: name)
    }

    func readTheme(_ session: Session, permit: ProfilePermit) throws -> ConversationTheme {
        try permit.check()
        try Task.checkCancellation()
        let result = try ProfileThemeFile(account: session.user.slotID, key: session.key, salt: session.salt).read()
        try permit.check()
        return result
    }

    func saveTheme(_ value: ConversationTheme, replacing expected: ConversationTheme,
                   session: Session, permit: ProfilePermit) throws {
        let file = ProfileThemeFile(account: session.user.slotID, key: session.key, salt: session.salt)
        try file.save(value, replacing: expected, permit: permit)
    }

    func saveProfile(_ edit: ProfileEdit, to file: ProfilePhotoFile,
                     permit: ProfilePermit) throws -> ProfilePublication {
        try permit.check()
        return try file.save(edit, permit: permit)
    }

    func discardProfile(_ retired: Set<DirectIdentity>, revision: UUID, file: ProfilePhotoFile,
                        permit: ProfilePermit) throws {
        try permit.check()
        try file.discard(retired, revision: revision, permit: permit)
    }

    func deliverProfile(to engine: PairedEngine, revision: UUID, legacy: Bool, file: ProfilePhotoFile,
                        permit: ProfilePermit) throws -> ProfileDelivery.Outcome {
        try permit.check()
        try Task.checkCancellation()
        do {
            // Only stage a local packet here. The conversation worker owns
            // all network I/O and waits for this transaction before flushing.
            return try file.advance(revision: revision, identity: engine.identity, legacy: legacy) { command in
                try permit.check()
                try Task.checkCancellation()
                guard try engine.perform(command) == 0 else { throw PairedFailure.uncertain }
            }
        } catch PairedFailure.invalid, PairedFailure.refused {
            // Never fix a rejected name by silently changing a shared image.
            return .attention
        } catch PairedFailure.unavailable {
            return .retry
        } catch let failure as PairedFailure {
            throw failure
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .attention
        }
    }

    private typealias Record = ProfilePINStorage

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrAccount as String: account,
         kSecAttrService as String: "pt.exsoria.xauxat.next.profile.v1",
         kSecAttrSynchronizable as String: false]
    }

    private func accounts() throws -> ProfileAccounts? {
        var request = query
        request[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = value as? Data else { throw ProfileIssue.storage }
        return try JSONDecoder().decode(ProfileAccounts.self, from: bytes)
    }

    func pinStatus(for scope: ProfileAccounts.Scope? = nil) throws
        -> (status: PINStatus, delay: ProfilePINRecord.Delay?, biometricID: UUID?)? {
        guard let original = try accounts() else { return nil }
        var stored = original
        let (status, delay) = stored.status(at: .now, for: scope)
        if stored != original { try saveAccounts(stored) }
        return (status, delay, stored.transfer == nil ? stored.primary.lock.biometric?.id : nil)
    }

    private func save(_ record: Record, for scope: ProfileAccounts.Scope) throws {
        guard var stored = try accounts(), stored.record(for: scope) != nil else { throw ProfileIssue.storage }
        switch scope {
        case .primary: stored.primary = record
        case .alternate: stored.alternate = record
        }
        try saveAccounts(stored)
    }

    private func saveAccounts(_ stored: ProfileAccounts, create: Bool = false) throws {
        guard stored.valid else { throw ProfileIssue.storage }
        let bytes = try JSONEncoder().encode(stored)
        let status: OSStatus
        if create {
            var entry = query
            entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            entry[kSecValueData as String] = bytes
            status = SecItemAdd(entry as CFDictionary, nil)
        } else {
            status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: bytes] as CFDictionary)
        }
        guard status == errSecSuccess else { throw ProfileIssue.storage }
    }

    static func derive(_ pin: String, salt: Data) throws -> SymmetricKey {
        guard pin.utf8.count == 6, pin.utf8.allSatisfy({ (48...57).contains($0) }) else {
            throw ProfileIssue.wrong
        }
        return try ProfileIdentities.key(pin, salt: salt)
    }

    private func context(_ rotated: Bool, scope: ProfileAccounts.Scope, identities: Bool) -> Data {
        if identities {
            return Data((scope == .alternate ? "XauXat-Next/alternate/v5" : "XauXat-Next/account/v5").utf8)
        }
        if scope == .alternate {
            return Data((rotated ? "XauXat-Next/alternate/v2" : "XauXat-Next/alternate/v1").utf8)
        }
        return rotated ? Data("XauXat-Next/account/v2".utf8) : Data()
    }

    private func record(_ session: Session) throws -> Record {
        let rotated = session.changedLogin != nil
        let identities = session.identities != nil
        var bytes: Data
        if var profiles = session.identities {
            guard profiles.valid, rotated else { throw ProfileIssue.storage }
            try profiles.update(session.entry, grant: session.grant)
            bytes = try JSONEncoder().encode(profiles)
        } else if rotated {
            var payload = session.entry
            defer { payload.dataKey.resetBytes(in: 0..<payload.dataKey.count) }
            bytes = try JSONEncoder().encode(payload)
        } else {
            bytes = try JSONEncoder().encode(session.user)
        }
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        let binding = context(rotated, scope: session.scope, identities: identities)
        guard let sealed = try AES.GCM.seal(bytes, using: session.login.key, authenticating: binding).combined else {
            throw ProfileIssue.storage
        }
        let lock = ProfilePINRecord(salt: session.login.salt, sealed: sealed, biometric: session.biometric)
        return Record(lock: lock, rotated: rotated, identities: identities)
    }

    private func open(_ stored: Record, key: SymmetricKey, scope: ProfileAccounts.Scope,
                      paired: Bool, paused: Bool = false, denied: PINStatus? = nil,
                      grant: ProfileIdentities.Grant? = nil) throws -> Session {
        let lock = stored.lock
        let box = try AES.GCM.SealedBox(combined: lock.sealed)
        let binding = context(stored.rotated, scope: scope, identities: stored.identities)
        guard var bytes = try? AES.GCM.open(box, using: key, authenticating: binding) else {
            if let denied { throw ProfileIssue.denied(denied) }
            throw ProfileIssue.storage
        }
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        var session: Session
        guard grant == nil || stored.identities else { throw ProfileIssue.storage }
        if stored.identities {
            let profiles = try JSONDecoder().decode(ProfileIdentities.self, from: bytes)
            guard profiles.valid else { throw ProfileIssue.storage }
            let entry = try profiles.item(grant)
            session = Session(user: entry.user, key: entry.key, salt: entry.dataSalt,
                              biometric: lock.biometric, changedLogin: .init(key: key, salt: lock.salt),
                              identities: profiles, grant: grant)
        } else if stored.rotated {
            var payload = try JSONDecoder().decode(RotatedProfile.self, from: bytes)
            defer { payload.dataKey.resetBytes(in: 0..<payload.dataKey.count) }
            guard payload.dataKey.count == 32, payload.dataSalt.count == 16 else { throw ProfileIssue.storage }
            session = Session(user: payload.user, key: SymmetricKey(data: payload.dataKey), salt: payload.dataSalt,
                              biometric: lock.biometric, changedLogin: .init(key: key, salt: lock.salt))
        } else {
            let user = try JSONDecoder().decode(UserProfile.self, from: bytes)
            session = Session(user: user, key: key, salt: lock.salt, biometric: lock.biometric)
        }
        guard session.user.archive?.valid != false else { throw ProfileIssue.storage }
        session.scope = scope
        session.paired = paired
        session.paused = paused
        return session
    }

    func create(name: String, pin: String, approval: Approval?, notifications: XauPushIntent?) throws -> Session {
        guard try !transferPending() else { throw XauBackupIssue.interrupted }
        var bytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, 16, &bytes) == errSecSuccess else { throw ProfileIssue.storage }
        let salt = Data(bytes)
        let session = Session(user: UserProfile(slotID: UUID(), name: name, approval: approval,
                                                notifications: notifications),
                              key: try Self.derive(pin, salt: salt), salt: salt)
        try saveAccounts(ProfileAccounts(primary: record(session)), create: true)
        return session
    }

    func createAlternate(verified: Session, name: String, pin: String, permit: ProfilePermit) throws {
        try permit.check()
        guard verified.scope == .primary, verified.biometric == nil,
              var stored = try accounts(), !stored.paired, stored.primary.lock.biometric == nil,
              PairedConversation.validName(name) else { throw ProfileIssue.storage }
        _ = try latest(verified)
        guard try Self.derive(pin, salt: verified.login.salt) != verified.login.key else {
            throw ProfileIssue.samePIN
        }
        var bytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw ProfileIssue.storage
        }
        let salt = Data(bytes)
        let id = UUID()
        guard id != verified.user.slotID, salt != verified.salt else { throw ProfileIssue.storage }
        let other = Session(user: UserProfile(slotID: id, name: name, approval: nil),
                            key: try Self.derive(pin, salt: salt), salt: salt, scope: .alternate, paired: true)
        let saved = try record(other)
        let check = try open(saved, key: other.key, scope: .alternate, paired: true)
        guard check.user.slotID == id, try accounts() == stored else { throw ProfileIssue.storage }
        stored.alternate = saved
        try permit.check()
        try Task.checkCancellation()
        try saveAccounts(stored)
    }

    func unlock(_ pin: String, for target: ProfileAccounts.Scope? = nil, managing: Bool = false,
                grant: ProfileIdentities.Grant? = nil, appUnlock: ProfilePermit? = nil) throws -> Session {
        guard grant == nil || target != nil else { throw ProfileIssue.storage }
        guard let original = try accounts(), target != .alternate || (original.paired && (!original.paused || managing)) else {
            throw ProfileIssue.storage
        }
        let now = PINClock.now
        var previous = original
        let (status, _) = previous.status(at: now, for: target)
        var stored = previous
        guard let failure = stored.reserve(at: now, for: target) else {
            if previous != original { try saveAccounts(previous) }
            throw ProfileIssue.denied(status)
        }
        try saveAccounts(stored)
        var match: Session?
        for scope in stored.candidates(for: target) {
            guard let item = stored.record(for: scope) else { continue }
            let key = try Self.derive(pin, salt: item.lock.salt)
            do {
                let session = try open(item, key: key, scope: scope, paired: stored.paired,
                                       paused: stored.paused, denied: failure, grant: grant)
                guard match == nil else { throw ProfileIssue.storage }
                match = session
            } catch ProfileIssue.denied { continue }
        }
        if let appUnlock, let gate = stored.emergencyCredential(for: target, explicitUnlock: true, matched: match != nil) {
            return try promote(pin, gate: gate, stored: stored, failure: failure, permit: appUnlock)
        }
        guard var match else { throw ProfileIssue.denied(failure) }
        guard try accounts() == stored else { throw ProfileIssue.storage }
        previous.succeeded(match.scope)
        if previous.retirement != nil {
            guard target == nil, let appUnlock else { throw ProfileIssue.storage }
            // A cleanup error must not charge an authenticated PIN attempt.
            try saveAccounts(previous)
            try appUnlock.check()
            try completeRetirement(&previous)
        }
        try saveAccounts(previous)
        match.duressEnabled = match.scope == .primary && previous.duress != nil
        if match.scope == .primary, let receipt = stored.transfer {
            guard target == nil else { throw ProfileIssue.storage }
            match.transferred = receipt
        }
        return match
    }

    func biometricUnlock(_ id: UUID, using prompt: any AppBiometricRequest) throws -> Session {
        guard let current = try accounts(), !current.paired, current.transfer == nil else { throw AppBiometricError.unavailable }
        let stored = current.primary
        guard stored.lock.biometricAvailable,
              let binding = stored.lock.biometric, binding.id == id else { throw AppBiometricError.unavailable }
        try Task.checkCancellation()
        let key = try binding.recover(salt: stored.lock.salt, request: prompt)
        let verified = try open(stored, key: key, scope: .primary, paired: false)
        guard try accounts() == current else { throw ProfileIssue.storage }
        guard !prompt.cancelled else { throw AppBiometricError.cancelled }
        return verified
    }

    private func managementState(_ owner: Session, permit: ProfilePermit) throws -> ProfileAccounts {
        try permit.check()
        try Task.checkCancellation()
        guard owner.scope == .primary, owner.paired, let stored = try accounts(),
              stored.paired, stored.paused == owner.paused else { throw ProfileIssue.storage }
        _ = try latest(owner)
        return stored
    }

    func confirmAlternate(_ pin: String, owner: Session, permit: ProfilePermit) throws -> Session {
        _ = try managementState(owner, permit: permit)
        let other = try unlock(pin, for: .alternate, managing: true)
        try permit.check()
        try Task.checkCancellation()
        return other
    }

    func manageAlternate(_ action: XauProfile.AlternateChange, owner: Session,
                         other: Session?, permit: ProfilePermit) throws -> Bool {
        var stored = try managementState(owner, permit: permit)
        guard stored.duress == nil else { throw ProfileIssue.storage }
        switch action {
        case .pause:
            guard !stored.paused else { throw ProfileIssue.storage }
            stored.paused = true
        case .resume, .pin:
            guard let other, other.scope == .alternate, other.user.slotID != owner.user.slotID,
                  other.paused == stored.paused else { throw ProfileIssue.storage }
            if case let .pin(value) = action {
                guard try Self.derive(value, salt: owner.login.salt) != owner.login.key else {
                    throw ProfileIssue.samePIN
                }
                _ = try rotate(other, to: value, using: nil, permit: permit, current: stored)
                return stored.paused
            }
            guard stored.paused else { throw ProfileIssue.storage }
            _ = try latest(other, managing: true)
            stored.paused = false
        }
        try permit.check()
        try Task.checkCancellation()
        try saveAccounts(stored)
        return stored.paused
    }

    func changePIN(_ verified: Session, to pin: String, using prompt: (any AppBiometricRequest)?,
                   permit: ProfilePermit) throws -> Session {
        try permit.check()
        guard verified.scope == .primary, let current = try accounts(), current.duress == nil,
              current.primary.lock.biometric == verified.biometric else {
            throw ProfileIssue.storage
        }
        if let other = current.alternate {
            let candidate = try Self.derive(pin, salt: other.lock.salt)
            do {
                _ = try open(other, key: candidate, scope: .alternate, paired: true, denied: .ready)
                throw ProfileIssue.samePIN
            } catch ProfileIssue.denied {
                // This new PIN is distinct from the existing alternate login.
            }
        }
        return try rotate(verified, to: pin, using: prompt, permit: permit, current: current)
    }

    private func rotate(_ verified: Session, to pin: String, using prompt: (any AppBiometricRequest)?,
                        permit: ProfilePermit, current: ProfileAccounts) throws -> Session {
        var next = try latest(verified, managing: true)
        let previous = verified.login
        guard try Self.derive(pin, salt: previous.salt) != previous.key else { throw ProfileIssue.samePIN }
        var random = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, random.count, &random) == errSecSuccess else {
            throw ProfileIssue.storage
        }
        let salt = Data(random)
        let key = try Self.derive(pin, salt: salt)
        try permit.check()
        try Task.checkCancellation()
        if let binding = verified.biometric {
            guard let prompt, !prompt.cancelled else { throw AppBiometricError.cancelled }
            next.biometric = try binding.replacing(previous.key, salt: previous.salt,
                                                   with: key, newSalt: salt, request: prompt)
        }
        next.changedLogin = .init(key: key, salt: salt)
        let item = try record(next)
        let check = try open(item, key: key, scope: verified.scope, paired: current.paired,
                             paused: current.paused, grant: verified.grant)
        guard check.user.slotID == verified.user.slotID, check.key == verified.key,
              check.salt == verified.salt, try accounts() == current else { throw ProfileIssue.storage }
        try permit.check()
        try Task.checkCancellation()
        guard prompt?.cancelled != true else { throw AppBiometricError.cancelled }
        // A single SecItemUpdate publishes both ways to unlock the account.
        // Until then the previous PIN and biometric grant remain valid.
        try save(item, for: verified.scope)
        return next
    }

    func changeBiometrics(_ verified: Session, enabled: Bool, using prompt: any AppBiometricRequest) throws -> UUID? {
        guard verified.scope == .primary, let all = try accounts(), !all.paired else { throw ProfileIssue.storage }
        let current = all.primary
        guard current.lock.salt == verified.login.salt, current.lock.attempts == 0,
              current.lock.biometric == verified.biometric, enabled == (current.lock.biometric == nil) else {
            throw ProfileIssue.storage
        }
        try Task.checkCancellation()
        var next = current
        if enabled {
            next.lock.biometric = try ProfileBiometricBinding(profile: verified.login.key, salt: current.lock.salt,
                                                             request: prompt)
        } else {
            next.lock.biometric = nil
        }
        do {
            guard try accounts() == all else { throw ProfileIssue.storage }
            try Task.checkCancellation()
            guard !prompt.cancelled else { throw AppBiometricError.cancelled }
            try save(next, for: .primary)
        } catch {
            if let added = next.lock.biometric { try? prompt.remove(added.id) }
            throw error
        }
        // Removing the binding durably destroys the wrapped profile key.
        // A failed cleanup can leave only an unrelated random wrapping key.
        if let prior = current.lock.biometric { try? prompt.remove(prior.id) }
        return next.lock.biometric?.id
    }

    // Both updates must preserve the latest sealed values and must never
    // clear a failure recorded after this authentication.
    private func latest(_ authenticated: Session, managing: Bool = false) throws -> Session {
        guard let all = try accounts(), let current = all.record(for: authenticated.scope),
              authenticated.scope != .primary || all.transfer == nil,
              managing || authenticated.scope != .alternate || !all.paused,
              current.lock.salt == authenticated.login.salt,
              current.lock.attempts == 0 else {
            throw ProfileIssue.storage
        }
        var session = try open(current, key: authenticated.login.key, scope: authenticated.scope,
                               paired: all.paired, paused: all.paused, grant: authenticated.grant)
        session.duressEnabled = session.scope == .primary && all.duress != nil
        guard session.user.slotID == authenticated.user.slotID,
              session.salt == authenticated.salt, session.key == authenticated.key else {
            throw ProfileIssue.storage
        }
        return session
    }

    func previews(_ session: Session, password: String?, permit: ProfilePermit) throws -> [XauIdentityPreview] {
        try permit.check()
        let profiles = session.identities ?? ProfileIdentities(first: session.entry)
        let entries: [(UUID, RotatedProfile)]
        if let password {
            entries = try profiles.matches(password)
            guard !entries.isEmpty else { throw XauIdentityIssue.password }
        } else {
            entries = profiles.visible.map { ($0.id, $0) }
        }
        return try entries.map { id, entry in
            try permit.check()
            try Task.checkCancellation()
            let file = ProfilePhotoFile(account: entry.id, key: entry.key, salt: entry.dataSalt)
            let profile = try? file.read(name: entry.user.name)
            return XauIdentityPreview(id: id, name: profile?.name ?? entry.user.name,
                                      photo: profile?.photo, active: entry.id == session.user.slotID,
                                      protected: password != nil, hasPushIntent: entry.user.notifications != nil)
        }
    }

    func choose(_ choice: XauIdentityChoice, from authenticated: Session, permit: ProfilePermit,
                initialPhoto: ProfilePhoto? = nil) throws -> Session {
        try permit.check()
        try Task.checkCancellation()
        let current = try latest(authenticated)
        var profiles = current.identities ?? ProfileIdentities(first: current.entry)
        if current.duressEnabled {
            guard case .select = choice else { throw XauIdentityIssue.duress }
        }
        guard choice.permitted(visible: profiles.ids, access: .current) else {
            throw XauIdentityIssue.unavailable
        }
        var grant = current.grant
        var persist = true
        var created: UUID?
        switch choice {
        case let .create(name):
            guard PairedConversation.validName(name) else { throw XauIdentityIssue.unavailable }
            guard try !previews(current, password: nil, permit: permit).contains(where: {
                $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame
            }) else { throw XauIdentityIssue.duplicateName }
            let id = UUID()
            try profiles.add(UserProfile(slotID: id, name: name, approval: nil))
            created = id
            grant = nil
        case let .select(id):
            try profiles.select(id)
            grant = nil
        case let .protect(id, password):
            try profiles.protect(id, password: password)
        case let .open(id, password):
            // A protected identity is never persisted as the default at login.
            grant = try profiles.grant(for: id, password: password)
            persist = false
        case let .unprotect(id, password):
            let activate = grant?.id == id
            try profiles.unprotect(id, password: password, activate: activate)
            if activate { grant = nil }
        }
        guard profiles.valid else { throw XauIdentityIssue.unavailable }
        let entry = try profiles.item(grant)
        guard initialPhoto == nil || created == entry.id else { throw XauIdentityIssue.unavailable }
        let next = Session(user: entry.user, key: entry.key, salt: entry.dataSalt, biometric: current.biometric,
                           changedLogin: current.login, scope: current.scope, paired: current.paired,
                           paused: current.paused, duressEnabled: current.duressEnabled, identities: profiles, grant: grant)
        if persist {
            let updated = try record(next)
            let verified = try open(updated, key: current.login.key, scope: current.scope,
                                    paired: current.paired, paused: current.paused, grant: grant)
            guard verified.user.slotID == entry.id, verified.key == next.key,
                  verified.salt == next.salt else { throw XauIdentityIssue.unavailable }
            // Only stage the new slot. No recipient or photo state is copied
            // from the identity that authorised the creation.
            var staged: URL?
            if let initialPhoto {
                let file = ProfilePhotoFile(account: entry.id, key: entry.key, salt: entry.dataSalt)
                let url = try file.location()
                guard !FileManager.default.fileExists(atPath: url.path) else { throw XauIdentityIssue.unavailable }
                let name = next.user.name
                let edit = ProfileEdit(session: UUID(), account: entry.id, previousName: name,
                                       current: ProfilePublication(account: entry.id, name: name, photo: nil),
                                       name: name, photo: initialPhoto, recipients: [],
                                       removeUnreadable: false, confirmPhotoAgain: false)
                _ = try file.save(edit, permit: permit)
                staged = url
            }
            do {
                try permit.check()
                try Task.checkCancellation()
                try save(updated, for: current.scope)
            } catch {
                if let staged { try? FileManager.default.removeItem(at: staged) }
                throw error
            }
        }
        return next
    }

    func approve(_ authenticated: Session, approval: Approval) throws -> Session {
        var session = try latest(authenticated)
        session.user.approval = approval
        try save(record(session), for: session.scope)
        return session
    }

    func changeArchive(_ session: Session, to archive: ConversationArchive) throws -> Session {
        var next = try latest(session)
        guard archive.valid, next.user.archive == session.user.archive else {
            throw ProfileIssue.storage
        }
        next.user.archive = archive
        let updated = try record(next)
        try Task.checkCancellation()
        try save(updated, for: next.scope)
        return next
    }

    func updatePush(_ session: Session, to intent: XauPushIntent, permit: ProfilePermit) throws -> Session {
        var next = try latest(session)
        guard !next.duressEnabled || intent.mode == .off else { throw XauIdentityIssue.duress }
        guard next.scope == .primary, next.grant == nil, next.user.notifications == session.user.notifications else {
            throw ProfileIssue.storage
        }
        next.user.notifications = intent
        let updated = try record(next)
        try permit.check()
        try Task.checkCancellation()
        try save(updated, for: next.scope)
        return next
    }

    func configureSharing(_ session: Session, enabled: Bool, existing: XauShareInbox?,
                          permit: ProfilePermit) throws -> XauShareInbox? {
        var next = try latest(session)
        guard !next.duressEnabled || !enabled else { throw XauIdentityIssue.duress }
        guard next.scope == .primary, next.grant == nil, next.user.sharing == session.user.sharing else {
            throw ProfileIssue.storage
        }
        if enabled, next.identities?.visible.contains(where: {
            $0.id != next.user.slotID && $0.user.sharing == true
        }) == true {
            throw XauIdentityIssue.otherShare
        }
        try permit.check()
        try Task.checkCancellation()
        if !enabled {
            guard let existing else { throw ProfileIssue.storage }
            next.user.sharing = false
            let updated = try record(next)
            try existing.deactivate()
            try save(updated, for: next.scope)
            return nil
        }
        let inbox = try XauShareInbox.activate(owner: next.user.slotID, key: next.key, salt: next.salt)
        if next.user.sharing != true {
            do {
                next.user.sharing = true
                try permit.check()
                try Task.checkCancellation()
                try save(record(next), for: next.scope)
            } catch {
                try? inbox.deactivate()
                throw error
            }
        }
        return inbox
    }
}

extension XauProfile {
    /// Proof for one request in the current foreground session. A new
    /// conversation PIN must differ from the app PIN, without retaining it.
    struct ConversationOwner: Sendable {
        let request: ConversationLock.Request
        fileprivate let key: SymmetricKey
        fileprivate let salt: Data
        fileprivate let permit: ProfilePermit

        func check() throws { try permit.check() }

        func accepts(_ pin: String) throws -> Bool {
            try check()
            return try ProfileStore.derive(pin, salt: salt) != key
        }
    }

    nonisolated static func conversationKey(_ pin: String, salt: Data) throws -> SymmetricKey {
        try ProfileStore.derive(pin, salt: salt)
    }

    func verifyOwner(_ pin: String, for request: ConversationLock.Request) async throws -> ConversationOwner {
        let session = try await authenticateOwner(pin, owner: request.scope.owner)
        return ConversationOwner(request: request, key: session.login.key, salt: session.login.salt,
                                 permit: credentialPermit)
    }

    func verifyDeletionPIN(_ pin: String, owner: UUID) async throws {
        _ = try await authenticateOwner(pin, owner: owner)
    }

    // The app PIN uses the same durable attempt budget as App Lock. Only
    // release a wrapping key for this vault in the current foreground session.
    struct VaultAuthority: Sendable {
        fileprivate let owner: UUID
        fileprivate let vault: UUID
        fileprivate let key: SymmetricKey
        fileprivate let loginKey: SymmetricKey
        fileprivate let salt: Data
        fileprivate let permit: ProfilePermit

        func wrappingKey(owner: UUID, vault: UUID, salt: Data, separate: String?) throws -> SymmetricKey {
            try permit.check()
            guard self.owner == owner, self.vault == vault else { throw PersonalVault.Failure.stale }
            if let separate {
                guard try ProfileStore.derive(separate, salt: self.salt) != loginKey else {
                    throw PersonalVault.Failure.samePIN
                }
                return try ProfileStore.derive(separate, salt: salt)
            }
            let context = Data("pt.exsoria.xauxat.next.vault.app.v1/\(owner)/\(vault)".utf8)
            return HKDF<SHA256>.deriveKey(inputKeyMaterial: key, salt: salt, info: context, outputByteCount: 32)
        }
    }

    func vaultAuthority(_ pin: String, owner: UUID, vault: UUID) async throws -> VaultAuthority {
        let session = try await authenticateOwner(pin, owner: owner)
        guard foreground(), slotID == owner else { throw PersonalVault.Failure.stale }
        return VaultAuthority(owner: owner, vault: vault, key: session.key, loginKey: session.login.key,
                              salt: session.login.salt, permit: credentialPermit)
    }

    func vaultPermit(for owner: UUID) throws -> ProfilePermit {
        guard foreground(), slotID == owner, name != nil else { throw PersonalVault.Failure.stale }
        return profilePermit
    }

    private func authenticateOwner(_ pin: String, owner: UUID) async throws -> Session {
        guard !busy, slotID == owner, name != nil, !Task.isCancelled, let scope = settingsSession?.scope else {
            throw ConversationLock.Issue.unavailable
        }
        let start = generation
        busy = true
        defer { busy = false }
        do {
            let session = try await store.unlock(pin, for: scope, grant: settingsSession?.grant)
            guard start == generation, !Task.isCancelled, session.user.slotID == slotID else {
                throw ConversationLock.Issue.unavailable
            }
            pinStatus = .ready
            return session
        } catch {
            if start == generation, case let ProfileIssue.denied(status) = error {
                pinStatus = status
                throw ConversationLock.Issue.denied(status)
            }
            throw ConversationLock.Issue.unavailable
        }
    }
}

extension XauProfile {
    enum ArchiveAccess {
        case archived
        case management(UUID)
        case failure(String)
    }

    /// Direct chats use App Lock. A request to hide one row does not grant
    /// access to the list or to any other conversation.
    func authenticateArchive(pin: String, hiding target: ConversationArchive.Entry?,
                             current: @MainActor () -> Bool) async -> ArchiveAccess {
        await authenticateArchive(pin: pin, hidingSelection: target.map { [$0] }, current: current)
    }

    func authenticateArchive(pin: String, hidingSelection targets: [ConversationArchive.Entry]?,
                             current: @MainActor () -> Bool) async -> ArchiveAccess {
        let failed = ArchiveAccess.failure(ProfileIssue.storage.message)
        guard let owner = slotID, name != nil, !busy, current(), !Task.isCancelled,
              let scope = settingsSession?.scope else { return failed }
        archiveManager = nil
        busy = true
        defer { busy = false }
        let start = generation
        do {
            let session = try await store.unlock(pin, for: scope, grant: settingsSession?.grant)
            guard start == generation, owner == session.user.slotID, owner == slotID,
                  (session.user.archive ?? ConversationArchive()) == archive,
                  current(), !Task.isCancelled else { return failed }
            pinStatus = .ready
            if let targets {
                guard let next = archive.archiving(targets) else { return failed }
                _ = try await store.changeArchive(session, to: next)
                guard start == generation else { return failed }
                archive = next
                return .archived
            }
            let grant = UUID()
            archiveManager = (grant, session)
            return .management(grant)
        } catch {
            if start == generation, case let ProfileIssue.denied(status) = error { pinStatus = status }
            return .failure((error as? ProfileIssue)?.message ?? ProfileIssue.storage.message)
        }
    }

    func managesArchive(_ grant: UUID) -> Bool {
        guard let manager = archiveManager else { return false }
        return manager.id == grant && slotID == manager.session.user.slotID && name != nil
    }

    func closeArchive(_ grant: UUID) {
        if archiveManager?.id == grant { archiveManager = nil }
    }

    func unarchive(_ target: ConversationArchive.Entry, grant: UUID) async -> Bool {
        guard !busy, managesArchive(grant), let manager = archiveManager, !Task.isCancelled,
              let next = archive.changing(target, archived: false) else { return false }
        busy = true
        defer { busy = false }
        let start = generation
        do {
            let updated = try await store.changeArchive(manager.session, to: next)
            guard start == generation else { return false }
            archive = next
            if managesArchive(grant) { archiveManager = (grant, updated) }
            return true
        } catch { return false }
    }
}
