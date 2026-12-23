import Combine
import CommonCrypto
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
    @Published private(set) var busy = false
    @Published private(set) var pinStatus: PINStatus = .ready
    @Published private var biometricID: UUID?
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
    private var photoFile: ProfilePhotoFile?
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
        archiveManager = nil
        pending = nil
        photoFile = nil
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
                stage = .create
            }
        } catch { stage = .unavailable }
    }

    // The visible challenge owns this task. Refresh the Keychain on entry,
    // return from suspension and expiry. Only the countdown ticks in memory.
    func watchPIN() async {
        let current = generation
        while !Task.isCancelled, current == generation, !busy {
            do {
                guard let state = try await store.pinStatus() else { throw ProfileIssue.storage }
                guard !Task.isCancelled, current == generation, !busy else { return }
                pinStatus = state.status
                biometricID = state.biometricID
                guard let delay = state.delay else { return }
                while !Task.isCancelled, current == generation, !busy {
                    let remaining = delay.remaining(at: .now)
                    if remaining <= 0 { break }
                    pinStatus = .waiting(Int(ceil(remaining)))
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                }
            } catch {
                guard !Task.isCancelled, current == generation, !busy else { return }
                if name == nil { stage = .unavailable }
                return
            }
        }
    }

    func submit(displayName: String, pin: String, access: PairedAccess?, agreed: Bool) async {
        await authenticate(displayName: displayName, pin: pin, access: access, agreed: agreed, using: nil)
    }

    func biometricUnlock(access: PairedAccess?, automatic: Bool) async {
        guard canUseBiometrics, !automatic || automaticUnlock, foreground(), !Task.isCancelled,
              let id = biometricID else { return }
        automaticUnlock = false
        await authenticate(displayName: "", pin: "", access: access, agreed: false, using: id)
    }

    private func authenticate(displayName: String, pin: String, access: PairedAccess?, agreed: Bool,
                              using biometric: UUID?) async {
        guard !busy else { return }
        busy = true
        defer { finishRequest() }
        let current = generation
        let requested = access.map(Approval.init)
        do {
            let session: Session
            switch stage {
            case .create:
                guard PairedConversation.validName(displayName), access == nil || agreed else { return }
                session = try await store.create(name: displayName, pin: pin, approval: requested)
            case .unlock:
                automaticUnlock = false
                if let biometric {
                    let prompt = newRequest()
                    request = prompt
                    try await verify(prompt, reason: "Desbloquear o XauXat", generation: current)
                    session = try await store.biometricUnlock(biometric, using: prompt)
                    guard foreground() else { return }
                } else {
                    session = try await store.unlock(pin)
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
            biometricID = session.biometric?.id
            if let requested, session.user.approval != requested {
                pending = session
                stage = .approve
                return
            }
            let file = ProfilePhotoFile(account: session.user.slotID, key: session.key, salt: session.salt)
            // A damaged optional file must not lock the account or silently
            // propagate a photo removal to all existing contacts.
            let loaded = try? await store.readPhoto(file, name: session.user.name)
            guard generation == current, !Task.isCancelled else {
                stage = .unlock
                return
            }
            pending = nil
            approval = session.user.approval
            archive = session.user.archive ?? ConversationArchive()
            slotID = session.user.slotID
            photoFile = file
            publication = loaded
            name = session.user.name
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

    func savePhoto(_ photo: ProfilePhoto?, removeUnreadable: Bool = false) async -> Bool {
        guard !busy, let name, let photoFile, slotID == photoFile.account, !Task.isCancelled,
              ProfilePublication.canSave(photo, current: publication, removeUnreadable: removeUnreadable)
        else { return false }
        busy = true
        defer { busy = false }
        let current = generation
        do {
            try await store.writePhoto(photo, to: photoFile)
            guard generation == current else { return false }
            publication = ProfilePublication(account: photoFile.account, name: name, photo: photo)
            return true
        } catch { return false }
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

    // Both changes require a fresh app PIN, including when biometrics have
    // become unavailable. Never grant management of the archive this way.
    func changeBiometrics(enabled: Bool, pin: String) async -> String? {
        guard let owner = slotID, name != nil, !busy, foreground(), !Task.isCancelled,
              enabled != biometricsEnabled else { return ProfileIssue.storage.message }
        let current = generation
        busy = true
        defer { finishRequest() }
        do {
            let verified = try await store.unlock(pin)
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

private struct Approval: Codable, Equatable, Sendable {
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
    case storage, wrong, denied(PINStatus)
    var message: String {
        switch self {
        case .storage: return "Não foi possível aceder ao perfil neste dispositivo. Tenta novamente."
        case .wrong: return "PIN incorreto."
        case let .denied(status): return status.message ?? "PIN incorreto."
        }
    }
}

private struct UserProfile: Codable, Sendable {
    let slotID: UUID
    let name: String
    var approval: Approval?
    // Missing in older profiles. An unreadable value fails authentication
    // rather than exposing archived conversations as normal contacts.
    var archive: ConversationArchive?
}

private struct Session: Sendable {
    var user: UserProfile
    let key: SymmetricKey
    let salt: Data
    var biometric: ProfileBiometricBinding?
}

// Serialize access and keep Keychain I/O and passcode derivation off the main actor.
private actor ProfileStore {
    private let account: String
    init(account: String = "primary") { self.account = account }

    func readPhoto(_ file: ProfilePhotoFile, name: String) throws -> ProfilePublication {
        try file.read(name: name)
    }

    func writePhoto(_ photo: ProfilePhoto?, to file: ProfilePhotoFile) throws {
        try file.write(photo)
    }

    private typealias Record = ProfilePINRecord

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrAccount as String: account,
         kSecAttrService as String: "pt.exsoria.xauxat.next.profile.v1",
         kSecAttrSynchronizable as String: false]
    }

    private func read() throws -> Record? {
        var request = query
        request[kSecReturnData as String] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = value as? Data else { throw ProfileIssue.storage }
        let record = try JSONDecoder().decode(Record.self, from: bytes)
        guard record.valid else { throw ProfileIssue.storage }
        return record
    }

    func pinStatus() throws -> (status: PINStatus, delay: ProfilePINRecord.Delay?, biometricID: UUID?)? {
        guard let original = try read() else { return nil }
        var stored = original
        let status = stored.status(at: .now)
        if stored != original { try save(stored) }
        return (status, stored.delay, stored.biometric?.id)
    }

    private func save(_ record: Record, create: Bool = false) throws {
        let bytes = try JSONEncoder().encode(record)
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
        var result = [UInt8](repeating: 0, count: 32)
        defer { _ = result.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        let status = salt.withUnsafeBytes { bytes in
            pin.withCString { chars in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), chars, 6,
                                      bytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                      CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &result, 32)
            }
        }
        guard status == kCCSuccess else { throw ProfileIssue.storage }
        return SymmetricKey(data: result)
    }

    private func record(_ session: Session) throws -> Record {
        let bytes = try JSONEncoder().encode(session.user)
        guard let sealed = try AES.GCM.seal(bytes, using: session.key).combined else { throw ProfileIssue.storage }
        return Record(salt: session.salt, sealed: sealed, biometric: session.biometric)
    }

    func create(name: String, pin: String, approval: Approval?) throws -> Session {
        var bytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, 16, &bytes) == errSecSuccess else { throw ProfileIssue.storage }
        let salt = Data(bytes)
        let session = Session(user: UserProfile(slotID: UUID(), name: name, approval: approval),
                              key: try Self.derive(pin, salt: salt), salt: salt)
        try save(record(session), create: true)
        return session
    }

    func unlock(_ pin: String) throws -> Session {
        guard let original = try read() else { throw ProfileIssue.storage }
        var stored = original
        let now = PINClock.now
        guard let failure = stored.reserve(at: now) else {
            if stored != original { try save(stored) }
            throw ProfileIssue.denied(stored.status(at: now))
        }
        // Persist before trying the PIN. Terminating the app cannot reset the counter.
        try save(stored)
        let key = try Self.derive(pin, salt: stored.salt)
        let box = try AES.GCM.SealedBox(combined: stored.sealed)
        guard let bytes = try? AES.GCM.open(box, using: key) else { throw ProfileIssue.denied(failure) }
        let user = try JSONDecoder().decode(UserProfile.self, from: bytes)
        guard user.archive?.valid != false else { throw ProfileIssue.storage }
        try save(Record(salt: stored.salt, sealed: stored.sealed, biometric: stored.biometric))
        return Session(user: user, key: key, salt: stored.salt, biometric: stored.biometric)
    }

    func biometricUnlock(_ id: UUID, using prompt: any AppBiometricRequest) throws -> Session {
        guard let stored = try read(), stored.biometricAvailable,
              let binding = stored.biometric, binding.id == id else { throw AppBiometricError.unavailable }
        try Task.checkCancellation()
        let key = try binding.recover(salt: stored.salt, request: prompt)
        let box = try AES.GCM.SealedBox(combined: stored.sealed)
        let bytes = try AES.GCM.open(box, using: key)
        let user = try JSONDecoder().decode(UserProfile.self, from: bytes)
        guard user.archive?.valid != false, try read() == stored else { throw ProfileIssue.storage }
        guard !prompt.cancelled else { throw AppBiometricError.cancelled }
        return Session(user: user, key: key, salt: stored.salt, biometric: binding)
    }

    func changeBiometrics(_ verified: Session, enabled: Bool, using prompt: any AppBiometricRequest) throws -> UUID? {
        guard let current = try read(), current.salt == verified.salt, current.attempts == 0,
              current.biometric == verified.biometric, enabled == (current.biometric == nil) else {
            throw ProfileIssue.storage
        }
        try Task.checkCancellation()
        var next = current
        if enabled {
            next.biometric = try ProfileBiometricBinding(profile: verified.key, salt: current.salt, request: prompt)
        } else {
            next.biometric = nil
        }
        do {
            guard try read() == current else { throw ProfileIssue.storage }
            try Task.checkCancellation()
            guard !prompt.cancelled else { throw AppBiometricError.cancelled }
            try save(next)
        } catch {
            if let added = next.biometric { try? prompt.remove(added.id) }
            throw error
        }
        // Removing the binding durably destroys the wrapped profile key.
        // A failed cleanup can leave only an unrelated random wrapping key.
        if let prior = current.biometric { try? prompt.remove(prior.id) }
        return next.biometric?.id
    }

    // Both updates must preserve the latest sealed values and must never
    // clear a failure recorded after this authentication.
    private func latest(_ authenticated: Session) throws -> Session {
        guard let current = try read(), current.salt == authenticated.salt, current.attempts == 0 else {
            throw ProfileIssue.storage
        }
        let box = try AES.GCM.SealedBox(combined: current.sealed)
        let bytes = try AES.GCM.open(box, using: authenticated.key)
        let user = try JSONDecoder().decode(UserProfile.self, from: bytes)
        guard user.slotID == authenticated.user.slotID, user.archive?.valid != false else {
            throw ProfileIssue.storage
        }
        var session = authenticated
        session.user = user
        session.biometric = current.biometric
        return session
    }

    func approve(_ authenticated: Session, approval: Approval) throws -> Session {
        var session = try latest(authenticated)
        session.user.approval = approval
        try save(record(session))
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
        try save(updated)
        return next
    }
}

extension XauProfile {
    /// Proof for one request in the current foreground session. A new
    /// conversation PIN must differ from the app PIN, without retaining it.
    struct ConversationOwner: Sendable {
        let request: ConversationLock.Request
        fileprivate let key: SymmetricKey
        fileprivate let salt: Data

        func accepts(_ pin: String) throws -> Bool {
            try ProfileStore.derive(pin, salt: salt) != key
        }
    }

    nonisolated static func conversationKey(_ pin: String, salt: Data) throws -> SymmetricKey {
        try ProfileStore.derive(pin, salt: salt)
    }

    func verifyOwner(_ pin: String, for request: ConversationLock.Request) async throws -> ConversationOwner {
        let session = try await authenticateOwner(pin, owner: request.scope.owner)
        return ConversationOwner(request: request, key: session.key, salt: session.salt)
    }

    func verifyDeletionPIN(_ pin: String, owner: UUID) async throws {
        _ = try await authenticateOwner(pin, owner: owner)
    }

    private func authenticateOwner(_ pin: String, owner: UUID) async throws -> Session {
        guard !busy, slotID == owner, name != nil, !Task.isCancelled else {
            throw ConversationLock.Issue.unavailable
        }
        let start = generation
        busy = true
        defer { busy = false }
        do {
            let session = try await store.unlock(pin)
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
        let failed = ArchiveAccess.failure(ProfileIssue.storage.message)
        guard let owner = slotID, name != nil, !busy, current(), !Task.isCancelled else { return failed }
        archiveManager = nil
        busy = true
        defer { busy = false }
        let start = generation
        do {
            let session = try await store.unlock(pin)
            guard start == generation, owner == session.user.slotID, owner == slotID,
                  (session.user.archive ?? ConversationArchive()) == archive,
                  current(), !Task.isCancelled else { return failed }
            pinStatus = .ready
            if let target {
                guard let next = archive.changing(target, archived: true) else { return failed }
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
