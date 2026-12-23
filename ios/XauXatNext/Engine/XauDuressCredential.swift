import CryptoKit
import Foundation

/// A one-shot credential for the ordinary app PIN screen. Its payload can
/// open only the latest alternate login. The primary key is never copied
/// here. The owner chooses and confirms all PINs while configuring it.
struct XauDuressCredential: Codable, Sendable {
    let owners: [UUID]
    var alternateKey: Data
    let replacement: UUID
    let empty: ProfilePINStorage

    private static func context(_ accounts: ProfileAccounts) throws -> Data {
        guard let alternate = accounts.alternate, !accounts.paused, accounts.transfer == nil,
              accounts.retirement == nil else { throw Failure.unavailable }
        return Data("XauXat-Next/duress/v1".utf8) + accounts.primary.lock.salt + alternate.lock.salt
    }

    static func salt() -> Data { SymmetricKey(size: .bits128).withUnsafeBytes { Data($0) } }

    func seal(using key: SymmetricKey, salt: Data, in accounts: ProfileAccounts) throws -> ProfileAccounts.Duress {
        var bytes = try JSONEncoder().encode(self)
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        guard let box = try AES.GCM.seal(bytes, using: key, authenticating: Self.context(accounts)).combined else {
            throw Failure.unavailable
        }
        return .init(salt: salt, sealed: box)
    }

    static func open(_ gate: ProfileAccounts.Duress, using key: SymmetricKey,
                     in accounts: ProfileAccounts) throws -> Self? {
        let context = try context(accounts)
        let box = try AES.GCM.SealedBox(combined: gate.sealed)
        guard var bytes = try? AES.GCM.open(box, using: key, authenticating: context) else { return nil }
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        let item = try JSONDecoder().decode(Self.self, from: bytes)
        guard item.alternateKey.count == 32, !item.owners.isEmpty, Set(item.owners).count == item.owners.count,
              item.empty.lock.valid, item.empty.lock.biometric == nil, item.empty.lock.attempts == 0,
              !item.owners.contains(item.replacement) else { throw Failure.unavailable }
        return item
    }

    enum Failure: Error {
        case unavailable, identical, services, protected, alternate, plus
        var message: String {
            switch self {
            case .unavailable: return "Não foi possível alterar o PIN de coação. Confirma o acesso aos dados."
            case .identical: return "Escolhe um PIN diferente dos PINs da aplicação e de disfarce."
            case .services: return "Desliga as notificações e a partilha de outras apps nas identidades principais."
            case .protected: return "Torna visíveis os perfis protegidos da conta principal em Definições → Identidades."
            case .alternate: return "Configura um perfil de disfarce ativo antes de definires o PIN de coação."
            case .plus: return "A ativação do PIN de coação requer XauXat Plus."
            }
        }
    }
}
