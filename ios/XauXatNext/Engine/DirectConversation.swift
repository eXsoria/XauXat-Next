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

    /// Status shown in a sent bubble, in the words of the original's
    /// xauXatDeliveryStatusText. The original has one "Enviado" for accepted,
    /// delivered and read. Changes still in flight keep their own text.
    var delivery: (text: String, mark: XauMessageMeta.Mark?)? {
        if state == .received { return nil }
        if markedDeleted || liveFinishing || editPending { return (status, nil) }
        switch state {
        case .received: return nil
        case .queued: return ("Envio pendente", nil)
        case .sending: return ("A enviar para os relays", nil)
        // No equivalent in the original: the outcome is unknown, not retried.
        case .uncertain: return (status, .warning)
        case .rejected: return ("A entrega falhou", .failed)
        // Deliberate difference: the reference code (CIMetaView.swift,
        // statusIcon) draws a check mark after the word. By product
        // decision of 25/12/2026 the Next shows the word alone. Recorded in
        // ios/History.md.
        case .accepted, .delivered, .read: return ("Enviado", nil)
        }
    }
}

/// Metadata line of a bubble in the order of the original's ciMetaText:
/// delivery status, edited mark, time.
struct XauMessageMeta: Equatable, Sendable {
    /// Glyph after the status text of a message that needs attention.
    enum Mark: Equatable, Sendable { case warning, failed }

    let status: String?
    let edited: Bool
    let time: String?
    var mark: Mark?

    init(status: String?, edited: Bool, time: String?, mark: Mark? = nil) {
        self.status = status
        self.edited = edited
        self.time = time
        self.mark = mark
    }

    init(_ message: XauHistory.Message) {
        let delivery = message.delivery
        self.init(status: delivery?.text, edited: message.edited && !message.live,
                  time: message.createdAt.map { $0.formatted(date: .omitted, time: .shortened) },
                  mark: delivery?.mark)
    }

    var isEmpty: Bool { status == nil && !edited && time == nil }

    /// Whether the metadata is laid over the last line of text instead of
    /// taking a line of its own. Only plain received text qualifies. Text
    /// that reads right to left keeps the separate line, as the original
    /// does (`rightToLeft ? textNewLine`): its last line ends on the left,
    /// where the reserved room would be, while the metadata stays on the
    /// right and would cover the words.
    static func overlays(received: Bool, sticker: Bool, empty: Bool, text: String?, card: Bool) -> Bool {
        guard received, !sticker, !empty, !card, let text else { return false }
        // The reserved room follows the last paragraph, so its direction
        // is the one that counts: "Hello" and then a line of Arabic ends
        // on the left as well.
        let last = text.split(whereSeparator: \.isNewline).last.map(String.init) ?? text
        return !rightToLeft(last)
    }

    /// The direction of the first strong character, as the bidi algorithm
    /// picks a paragraph's direction.
    static func rightToLeft(_ text: String) -> Bool {
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF:
                return true
            default:
                if scalar.properties.isAlphabetic { return false }
            }
        }
        return false
    }

    /// Blank text appended to the last line of a received message so the
    /// metadata laid over it never covers words, as reserveSpaceForMeta does
    /// in the original. Figure spaces are as wide as digits and silent for
    /// VoiceOver; the word joiner keeps them from being trimmed at line end.
    var reserve: String {
        var width = 0
        if let status { width += status.count + 1 }
        if edited { width += 2 }
        if mark != nil { width += 2 }
        if let time { width += time.count }
        return width == 0 ? "" : "   " + String(repeating: "\u{2007}", count: width) + "\u{2060}"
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
