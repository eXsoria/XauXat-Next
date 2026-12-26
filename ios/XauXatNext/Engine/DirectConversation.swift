import Foundation
import UIKit
import Combine

@MainActor
protocol DirectHistory: AnyObject {
    func unlock() throws
    func lock()
    func create() async throws
    func messages() async throws -> [XauHistory.Message]
    func enqueue(_ text: String) async throws
}

extension XauHistory: DirectHistory {}

extension XauHistory.Message {
    struct RowID: Hashable, Sendable {
        let outgoing: Bool
        let bytes: Data
    }

    var rowID: RowID { RowID(outgoing: state != .received, bytes: id) }

    /// The original's xauXatWasSent: a relay accepted the message. Until
    /// then an outgoing bubble keeps its pending colour.
    var wasSent: Bool {
        switch state {
        case .accepted, .delivered, .read: return true
        case .received, .queued, .sending, .uncertain, .rejected: return false
        }
    }

    /// The colour state of this message's bubble, whichever view draws it.
    func bubbleSent(outgoing: Bool) -> Bool { !outgoing || wasSent }

    var status: String {
        if markedDeleted { return deletePending ? "A enviar marcação…" : "Marcada como eliminada" }
        if liveFinishing { return "A concluir…" }
        if editPending { return live ? "A atualizar…" : "A enviar edição…" }
        switch state {
        case .received: return "Recebida"
        case .queued: return "Pendente no iPhone"
        case .sending: return "A enviar"
        case .uncertain: return "Envio por confirmar"
        case .rejected: return "Recusada"
        case .accepted: return "Aceite pelo servidor"
        case .delivered: return "Entregue"
        case .read: return "Lida"
        }
    }
}

@MainActor
final class DirectConversation: NSObject, ObservableObject {
    enum Stage: Equatable {
        case initial, opening, ready, saving, locked, unavailable, checkHistory
    }

    @Published private(set) var stage: Stage = .initial
    @Published private(set) var rows: [XauHistory.Message] = []
    @Published private(set) var draft = ""
    @Published private(set) var warning: String?
    private let history: any DirectHistory
    private let allowCreation: Bool
    private var generation = UUID()

    convenience init(identity: DirectIdentity, allowCreation: Bool = true) {
        self.init(history: XauHistory(environment: identity.environment, profile: identity.profile,
                                      conversation: identity.conversation), allowCreation: allowCreation)
    }

    init(history: any DirectHistory, allowCreation: Bool = true) {
        self.history = history
        self.allowCreation = allowCreation
        super.init()
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification,
                     UIApplication.protectedDataWillBecomeUnavailableNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(revoke(_:)), name: name, object: nil)
        }
    }

    @objc private func revoke(_ notification: Notification) { lock() }

    func lock() {
        generation = UUID()
        history.lock()
        stage = .locked
        rows = []
        draft = ""
        warning = nil
    }

    func requestReopen() {
        let token = generation
        Task { [weak self] in
            guard let self = self, self.generation == token else { return }
            await self.open()
        }
    }

    // Only the explicit first action on the welcome screen can create. A
    // failed open or an uncertain write can only be followed by a read.
    func open() async {
        guard !Task.isCancelled,
              [Stage.initial, .locked, .unavailable, .checkHistory].contains(stage) else { return }
        let create = stage == .initial && allowCreation
        let token = generation
        stage = .opening
        do {
            try history.unlock()
            if create {
                do { try await history.create() }
                catch XauHistory.Failure.exists { /* Read and authenticate the existing file. */ }
            }
            guard token == generation else { return }
            try await refresh(token)
        } catch {
            guard token == generation else { return }
            lock()
            stage = .unavailable
        }
    }

    func edit(_ text: String) {
        guard stage == .ready else { return }
        draft = text
        warning = nil
    }

    var canSubmit: Bool {
        stage == .ready && !draft.allSatisfy(\.isWhitespace)
    }

    func submit() async {
        guard !Task.isCancelled, canSubmit else { return }
        let token = generation
        stage = .saving
        warning = nil
        do {
            try await history.enqueue(draft)
        } catch {
            guard token == generation else { return }
            switch error {
            case XauHistory.Failure.invalid:
                warning = "Encurta a mensagem para a guardar."
                stage = .ready
            case XauHistory.Failure.busy:
                warning = "A fila está ocupada ou cheia. A mensagem não foi guardada."
                stage = .ready
            default:
                lock()
                stage = .checkHistory
            }
            return
        }
        guard token == generation else { return }
        draft = ""
        do {
            try await refresh(token)
        } catch {
            guard token == generation else { return }
            lock()
            stage = .checkHistory
        }
    }

    private func refresh(_ token: UUID) async throws {
        let result = try await history.messages()
        guard token == generation else { return }
        rows = result
        stage = .ready
    }
}
