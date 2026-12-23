import Foundation

enum ConnectionCheck: String {
    case unverified, checking, responded, noTor, rejected, unreachable, unavailable

    var title: String {
        switch self {
        case .unverified: return "Por verificar"
        case .checking: return "A verificar…"
        case .responded: return "Servidor disponível"
        case .noTor: return "Tor indisponível"
        case .rejected: return "Resposta inválida"
        case .unreachable: return "Sem resposta"
        case .unavailable: return "Indisponível"
        }
    }

    var message: String? {
        switch self {
        case .unverified: return nil
        case .checking: return "A aguardar a ligação pelo Tor e a resposta do servidor."
        case .responded: return "O servidor de mensagens respondeu pelo Tor."
        case .noTor: return "O Tor ainda não está pronto. Tenta novamente dentro de momentos."
        case .rejected: return "A resposta recebida não corresponde ao pedido."
        case .unreachable: return "Não foi possível confirmar a ligação a este servidor. Tenta novamente mais tarde."
        case .unavailable: return "Não foi possível iniciar a verificação."
        }
    }

    static func failure(_ error: Error) -> Self {
        switch error as? PairedFailure {
        case .blocked: return .noTor
        case .refused: return .rejected
        case .network: return .unreachable
        default: return .unavailable
        }
    }

    func report(connected: Bool, configured: Bool) -> String {
        "XauXat 2.0\ntor=\(connected ? "ready" : "unavailable")\n" +
        "messaging=\(configured ? "configured" : "unavailable")\nsmp_check=\(rawValue)"
    }
}
