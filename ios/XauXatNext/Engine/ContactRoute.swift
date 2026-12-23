import Foundation

/// A local observation, never a presence indicator. The engine selects public
/// authorities from the built-in catalogue and omits the private queue URIs.
struct ContactRoute: Decodable, Equatable, Sendable {
    enum Phase: String, Decodable, Sendable {
        case idle, waitingKey = "waiting_key", securing, waitingTest = "waiting_test", cleanup
    }

    enum Recovery: String, Decodable, Sendable {
        case ok, interrupted, retrying, newInvitation = "new_invitation"
    }

    let agentVersion: UInt16
    let pqEnabled, verified, confirmationPending, torReady, subscribed: Bool
    let receiving, sending: [String]
    let switchState: Phase
    let canSwitch, canAbort: Bool
    private let switchToken: String?
    let recoveryState: Recovery?
    private let canRecover: Bool?
    private let recoveryToken: String?

    enum CodingKeys: String, CodingKey {
        case agentVersion = "agent_version", pqEnabled = "pq_enabled", verified
        case confirmationPending = "confirmation_pending", torReady = "tor_ready"
        case subscribed, receiving, sending
        case switchState = "switch_state", canSwitch = "can_switch", canAbort = "can_abort"
        case switchToken = "switch_token"
        case recoveryState = "recovery_state", canRecover = "can_recover", recoveryToken = "recovery_token"
    }

    static func read(_ bytes: Data) throws -> Self {
        guard bytes.count <= 2048 else { throw PairedFailure.invalid }
        let info = try JSONDecoder().decode(Self.self, from: bytes)
        guard (7...8).contains(info.agentVersion), !info.subscribed || info.torReady,
              [info.receiving, info.sending].allSatisfy({ (1...2).contains($0.count) && $0.allSatisfy(authority) }),
              !info.canAbort || [.waitingKey, .securing].contains(info.switchState),
              !info.canSwitch || (info.torReady && info.switchState == .idle) else { throw PairedFailure.invalid }
        for token in [info.switchToken, info.recoveryToken].compactMap({ $0 }) {
            guard token.utf8.count == 44, let data = Data(base64Encoded: token),
                  data.count == 32, data.base64EncodedString() == token else { throw PairedFailure.invalid }
        }
        if info.switchToken == nil && (info.canAbort || info.canSwitch) { throw PairedFailure.invalid }
        if info.canRecover == true {
            guard info.recoveryState == .interrupted, info.recoveryToken != nil, info.torReady,
                  info.switchState == .idle, info.recoveryToken != info.switchToken else { throw PairedFailure.invalid }
        }
        return info
    }

    private static func authority(_ text: String) -> Bool {
        guard (62...68).contains(text.utf8.count) else { return false }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard let host = parts.first, host.utf8.count == 62, host.hasSuffix(".onion"),
              host.utf8.prefix(56).allSatisfy({ (97...122).contains($0) || (50...55).contains($0) })
        else { return false }
        if parts.count == 1 { return true }
        guard parts.count == 2, let port = UInt16(parts[1]), port != 0 else { return false }
        return String(port) == parts[1]
    }

    var network: String {
        if !torReady { return "Tor indisponível" }
        return subscribed ? "Subscrição confirmada" : "Subscrição por confirmar"
    }

    enum Action: String, Sendable {
        case start = "switch_address", abort = "abort_switch", recover = "recover_connection"

        var title: String {
            switch self {
            case .start: return "Alterar endereço de receção"
            case .abort: return "Cancelar alteração de endereço"
            case .recover: return "Tentar recuperar a ligação"
            }
        }

        var explanation: String {
            if self == .recover {
                return "O XauXat vai retomar a receção pelo Tor e tentar entregar as mensagens pendentes. O código de segurança e o histórico mantêm-se."
            }
            return self == .start
                ? "O XauXat vai criar uma nova fila noutro servidor através do Tor. A conversa e o código de segurança mantêm-se. O contacto precisa de estar online para concluir a alteração."
                : "A receção vai continuar pelo endereço atual. Se a alteração já tiver avançado, poderá ser tarde para cancelar."
        }
    }

    var status: String? {
        switch switchState {
        case .idle:
            switch recoveryState {
            case .interrupted: return "A ligação foi interrompida."
            case .retrying: return "A recuperar a ligação…"
            case .newInvitation: return "Para voltar a falar com este contacto, cria um novo convite. O histórico desta conversa continua aqui."
            default: return nil
            }
        case .waitingKey: return "A aguardar a resposta do contacto…"
        case .securing: return "A preparar a nova fila…"
        case .waitingTest: return "A confirmar a receção no novo endereço…"
        case .cleanup: return "A remover a fila que deixou de ser usada…"
        }
    }

    func command(_ action: Action) throws -> [String: String] {
        if action == .recover {
            guard canRecover == true, let recoveryToken else { throw PairedFailure.refused }
            return ["op": action.rawValue, "expected": recoveryToken]
        }
        guard let switchToken, action == .start ? canSwitch : canAbort else { throw PairedFailure.refused }
        return ["op": action.rawValue, "expected": switchToken]
    }

    var offerRecovery: Bool { canRecover == true && recoveryState == .interrupted }
    var needsRefresh: Bool { switchState != .idle || sending.count > 1 || recoveryState == .retrying }
}
