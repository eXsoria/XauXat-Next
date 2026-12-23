import CommonCrypto
import CryptoKit
import Foundation
import Security

struct XauIdentityPreview: Identifiable, Sendable {
    let id: UUID
    let name: String
    let photo: ProfilePhoto?
    let active: Bool
    let protected: Bool
    let hasPushIntent: Bool
}

enum XauIdentityIssue: Error {
    case unavailable, duplicateName, password, activeServices, otherShare, duress

    var message: String {
        switch self {
        case .duress: return "Desativa primeiro o PIN de coação em Privacidade e segurança."
        case .unavailable: return "Não foi possível aplicar a alteração. Tenta novamente."
        case .duplicateName: return "Já tens uma identidade visível com esse nome."
        case .password: return "Nenhum perfil encontrado com esta palavra-passe."
        case .activeServices:
            return "Abre esta identidade e desliga primeiro as notificações e a partilha de outras apps."
        case .otherShare:
            return "Outra identidade recebe as partilhas deste dispositivo. Desativa primeiro a partilha nessa identidade."
        }
    }
}

extension RotatedProfile {
    var id: UUID { user.slotID }
    var valid: Bool { dataKey.count == 32 && dataSalt.count == 16 && user.archive?.valid != false }
    var key: SymmetricKey { SymmetricKey(data: dataKey) }
}

/// One catalogue per PIN environment inside its existing Keychain seal.
/// A hidden entry has no cleartext display name or storage key in the
/// catalogue. Only an explicit password prompt may issue an in-memory grant.
struct ProfileIdentities: Codable, Sendable {
    struct Grant: Sendable {
        let id: UUID
        let key: SymmetricKey
    }

    private struct Locked: Codable, Sendable {
        let id: UUID
        let salt: Data
        var box: Data
    }

    private let binding: UUID
    private(set) var selected: UUID
    private(set) var visible: [RotatedProfile]
    private var locked: [Locked] = []

    init(first: RotatedProfile) {
        binding = UUID()
        selected = first.id
        visible = [first]
    }

    var ids: [UUID] { visible.map(\.id) }
    var hasProtected: Bool { !locked.isEmpty }

    mutating func makePortable() throws {
        guard !hasProtected else { throw XauBackupIssue.protected }
        visible = try visible.map { entry in
            var user = entry.user
            try user.prepareTransfer()
            return RotatedProfile(user: user, dataKey: entry.dataKey, dataSalt: entry.dataSalt)
        }
    }
    var valid: Bool {
        let all = ids + locked.map(\.id)
        return ids.contains(selected) && Set(all).count == all.count
            && visible.allSatisfy(\.valid) && locked.allSatisfy { $0.salt.count == 16 && !$0.box.isEmpty }
    }

    func item(_ grant: Grant?) throws -> RotatedProfile {
        if let grant {
            guard let entry = locked.first(where: { $0.id == grant.id }) else { throw XauIdentityIssue.unavailable }
            return try open(entry, key: grant.key)
        }
        guard let entry = visible.first(where: { $0.id == selected }) else { throw XauIdentityIssue.unavailable }
        return entry
    }

    mutating func update(_ entry: RotatedProfile, grant: Grant?) throws {
        guard entry.valid else { throw XauIdentityIssue.unavailable }
        if let grant {
            guard let i = locked.firstIndex(where: { $0.id == grant.id }),
                  try open(locked[i], key: grant.key).id == entry.id else {
                throw XauIdentityIssue.unavailable
            }
            locked[i].box = try seal(entry, token: grant.id, key: grant.key)
        } else {
            guard entry.id == selected, let i = visible.firstIndex(where: { $0.id == selected }) else {
                throw XauIdentityIssue.unavailable
            }
            visible[i] = entry
        }
    }

    mutating func select(_ id: UUID) throws {
        guard ids.contains(id) else { throw XauIdentityIssue.unavailable }
        selected = id
    }

    mutating func add(_ user: UserProfile) throws {
        let key = SymmetricKey(size: .bits256)
        visible.append(RotatedProfile(user: user, dataKey: key.withUnsafeBytes { Data($0) },
                                       dataSalt: try Self.salt()))
        selected = user.slotID
    }

    mutating func protect(_ id: UUID, password: String) throws {
        guard visible.count > 1, let i = visible.firstIndex(where: { $0.id == id }),
              XauIdentityChoice.validPassword(password) else { throw XauIdentityIssue.unavailable }
        let entry = visible[i]
        guard entry.user.sharing != true, (entry.user.notifications?.mode ?? .off) == .off else {
            throw XauIdentityIssue.activeServices
        }
        let salt = try Self.salt()
        let key = try Self.key(password, salt: salt)
        // Even the account UUID doubles as a storage selector. Leave only
        // a random token outside the password-protected payload.
        let token = UUID()
        let box = try seal(entry, token: token, key: key)
        let hidden = Locked(id: token, salt: salt, box: box)
        guard try open(hidden, key: key).id == id else { throw XauIdentityIssue.unavailable }
        locked.append(hidden)
        visible.remove(at: i)
        if selected == id { selected = visible[0].id }
    }

    func matches(_ password: String) throws -> [(UUID, RotatedProfile)] {
        guard XauIdentityChoice.validPassword(password) else { throw XauIdentityIssue.password }
        var result: [(UUID, RotatedProfile)] = []
        for entry in locked {
            try Task.checkCancellation()
            let key = try Self.key(password, salt: entry.salt)
            if let item = try? open(entry, key: key) { result.append((entry.id, item)) }
        }
        return result
    }

    func grant(for id: UUID, password: String) throws -> Grant {
        guard let entry = locked.first(where: { $0.id == id }),
              XauIdentityChoice.validPassword(password) else { throw XauIdentityIssue.password }
        let key = try Self.key(password, salt: entry.salt)
        _ = try open(entry, key: key)
        return Grant(id: id, key: key)
    }

    mutating func unprotect(_ id: UUID, password: String, activate: Bool) throws {
        let entry = try item(grant(for: id, password: password))
        locked.removeAll { $0.id == id }
        visible.append(entry)
        if activate { selected = entry.id }
    }

    private static func salt() throws -> Data {
        var bytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            throw XauIdentityIssue.unavailable
        }
        return Data(bytes)
    }

    static func key(_ password: String, salt: Data) throws -> SymmetricKey {
        var result = [UInt8](repeating: 0, count: 32)
        defer { _ = result.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
        let status = salt.withUnsafeBytes { bytes in
            password.withCString { chars in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2), chars, password.utf8.count,
                                      bytes.bindMemory(to: UInt8.self).baseAddress, salt.count,
                                      CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), 600_000, &result, 32)
            }
        }
        guard status == kCCSuccess else { throw XauIdentityIssue.unavailable }
        return SymmetricKey(data: result)
    }

    private func context(_ id: UUID) -> Data {
        Data("XauXat-Next/identity/v1/\(binding.uuidString)/\(id.uuidString)".utf8)
    }

    private func seal(_ entry: RotatedProfile, token: UUID, key: SymmetricKey) throws -> Data {
        var bytes = try JSONEncoder().encode(entry)
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        guard let combined = try AES.GCM.seal(bytes, using: key, authenticating: context(token)).combined else {
            throw XauIdentityIssue.unavailable
        }
        return combined
    }

    private func open(_ item: Locked, key: SymmetricKey) throws -> RotatedProfile {
        let box = try AES.GCM.SealedBox(combined: item.box)
        guard var bytes = try? AES.GCM.open(box, using: key, authenticating: context(item.id)) else {
            throw XauIdentityIssue.password
        }
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        let entry = try JSONDecoder().decode(RotatedProfile.self, from: bytes)
        guard entry.valid else { throw XauIdentityIssue.unavailable }
        return entry
    }
}
