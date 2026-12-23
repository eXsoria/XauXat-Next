import CryptoKit
import Foundation
import LocalAuthentication
import Security

// A new context for every challenge. The settings flow also needs a fresh
// app PIN. No context or biometric grant is shared with archives or chats.
protocol AppBiometricRequest: AnyObject, Sendable {
    var cancelled: Bool { get }
    func verify(_ reason: String) async throws
    func enroll(_ key: SymmetricKey, id: UUID) throws
    func read(_ id: UUID) throws -> SymmetricKey
    func remove(_ id: UUID) throws
    func cancel()
}

enum AppBiometricError: Error { case unavailable, cancelled }

final class DeviceBiometrics: AppBiometricRequest, @unchecked Sendable {
    private let context = LAContext()
    // The main actor can revoke a request while the storage actor checks
    // a Keychain result. Do not retain a valid token after revocation.
    private let lock = NSLock()
    private var revoked = false
    var cancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return revoked
    }

    static var label: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil)
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        default: return "Biometria"
        }
    }

    func verify(_ reason: String) async throws {
        context.localizedFallbackTitle = ""
        context.touchIDAuthenticationAllowableReuseDuration = 0
        let policy = LAPolicy.deviceOwnerAuthenticationWithBiometrics
        guard context.canEvaluatePolicy(policy, error: nil) else { throw AppBiometricError.unavailable }
        do {
            guard try await context.evaluatePolicy(policy, localizedReason: reason) else {
                throw AppBiometricError.unavailable
            }
        } catch let error as LAError {
            switch error.code {
            case .userCancel, .userFallback, .appCancel, .systemCancel:
                throw AppBiometricError.cancelled
            default: throw AppBiometricError.unavailable
            }
        }
        // Only the just-authenticated context may release the wrapping key.
        // Never start another prompt from the storage actor.
        context.interactionNotAllowed = true
    }

    func cancel() {
        lock.lock()
        revoked = true
        lock.unlock()
        context.invalidate()
    }

    private func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrAccount as String: id.uuidString,
         kSecAttrService as String: "pt.exsoria.xauxat.next.biometric.v1",
         kSecAttrSynchronizable as String: false]
    }

    func enroll(_ key: SymmetricKey, id: UUID) throws {
        guard let control = SecAccessControlCreateWithFlags(nil, kSecAttrAccessibleWhenPasscodeSetThisDeviceOnly,
                                                            .biometryCurrentSet, nil) else {
            throw AppBiometricError.unavailable
        }
        var bytes = key.withUnsafeBytes { Data($0) }
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        var entry = query(id)
        entry[kSecUseAuthenticationContext as String] = context
        entry[kSecAttrAccessControl as String] = control
        entry[kSecValueData as String] = bytes
        guard SecItemAdd(entry as CFDictionary, nil) == errSecSuccess else {
            throw AppBiometricError.unavailable
        }
    }

    func read(_ id: UUID) throws -> SymmetricKey {
        var entry = query(id)
        entry[kSecReturnData as String] = true
        entry[kSecUseAuthenticationContext as String] = context
        var value: CFTypeRef?
        guard SecItemCopyMatching(entry as CFDictionary, &value) == errSecSuccess,
              var bytes = value as? Data, bytes.count == 32 else { throw AppBiometricError.unavailable }
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        return SymmetricKey(data: bytes)
    }

    func remove(_ id: UUID) throws {
        var entry = query(id)
        let removal = LAContext()
        removal.interactionNotAllowed = true
        entry[kSecUseAuthenticationContext as String] = removal
        let status = SecItemDelete(entry as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw AppBiometricError.unavailable
        }
    }
}

extension ProfileBiometricBinding {
    private static func context(id: UUID, salt: Data) -> Data {
        Data("XauXat-Next/biometric/v1/\(id.uuidString)".utf8) + salt
    }

    // Neither the app PIN nor the profile key is written to the biometric
    // Keychain item. An interrupted enrollment leaves at most a random key.
    init(profile: SymmetricKey, salt: Data, request: any AppBiometricRequest) throws {
        let id = UUID()
        let key = SymmetricKey(size: .bits256)
        try self.init(profile: profile, salt: salt, id: id, key: key)
        try request.enroll(key, id: id)
        do {
            guard try request.read(id) == key else { throw AppBiometricError.unavailable }
        } catch {
            try? request.remove(id)
            throw error
        }
    }

    private init(profile: SymmetricKey, salt: Data, id: UUID, key: SymmetricKey) throws {
        var bytes = profile.withUnsafeBytes { Data($0) }
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        let aad = Self.context(id: id, salt: salt)
        guard let wrapped = try AES.GCM.seal(bytes, using: key, authenticating: aad).combined else {
            throw AppBiometricError.unavailable
        }
        self.init(id: id, wrapped: wrapped)
    }

    // Reseal under the same biometryCurrentSet item. No enrolment changes or
    // second Keychain write are needed when committing a new account PIN.
    func replacing(_ previous: SymmetricKey, salt: Data, with profile: SymmetricKey, newSalt: Data,
                   request: any AppBiometricRequest) throws -> Self {
        let key = try request.read(id)
        guard !request.cancelled, try recover(salt: salt, key: key) == previous else {
            throw AppBiometricError.unavailable
        }
        return try Self(profile: profile, salt: newSalt, id: id, key: key)
    }

    func recover(salt: Data, request: any AppBiometricRequest) throws -> SymmetricKey {
        try recover(salt: salt, key: request.read(id))
    }

    private func recover(salt: Data, key: SymmetricKey) throws -> SymmetricKey {
        let box = try AES.GCM.SealedBox(combined: wrapped)
        var bytes = try AES.GCM.open(box, using: key, authenticating: Self.context(id: id, salt: salt))
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        guard bytes.count == 32 else { throw AppBiometricError.unavailable }
        return SymmetricKey(data: bytes)
    }
}
