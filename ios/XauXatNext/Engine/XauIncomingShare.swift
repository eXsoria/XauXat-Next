import Combine
import Foundation
import UIKit

struct XauSharePreview: Sendable {
    let item: XauSharedItem
    let file: XauPickedAttachment?

    @MainActor static func prepare(_ item: XauSharedItem, lane: PairedLane) async throws -> Self {
        try item.validate()
        guard !item.message.contains("xauxat-code-lock:v1:"),
              !item.message.contains("xauxat-code-lock-file:v1:") else { throw PairedFailure.invalid }
        if let name = item.name {
            let original = ConversationAttachment(name: name, kind: item.kind.rawValue,
                                                  size: UInt64(item.data.count), ready: true,
                                                  cancelled: false, preview: nil)
            guard !original.restricted else { throw PairedFailure.invalid }
        }
        let file: XauPickedAttachment?
        switch item.kind {
        case .text, .link:
            var input = ConversationInput(text: item.message)
            guard input.submit() != nil else { throw PairedFailure.invalid }
            return Self(item: item, file: nil)
        case .image:
            let image = try await lane.run { XauAvatarPicker.thumbnail(bytes: item.data) }
            try Task.checkCancellation()
            file = image.flatMap { XauPickedAttachment.photo(UIImage(cgImage: $0)) }
        case .video:
            let movie = try await lane.run { try XauMovieInput.read(bytes: item.data).get() }
            try Task.checkCancellation()
            file = movie.selected()
        case .file:
            guard let name = item.name else { throw PairedFailure.invalid }
            file = XauPickedAttachment(name: name, kind: "file", data: item.data, preview: nil)
        }
        guard let file else { throw PairedFailure.invalid }
        _ = try ConversationAttachment.upload(file, caption: item.message)
        return Self(item: item, file: file)
    }

    func send(using inbox: XauShareInbox, permit: ProfilePermit, submit: () throws -> Void) throws {
        try permit.check()
        try XauShareCommit.send(item, consume: { try inbox.consume(item.id) }, submit: {
            try permit.check()
            try submit()
        }, restore: { try inbox.retry($0) }, finish: { inbox.finish(item.id) })
    }
}

/// One unlocked account, one pending confirmation, one submission at a time.
/// Dismissal drops previews. Only the extension's encrypted item survives.
@MainActor
final class XauIncomingShare: ObservableObject {
    struct Sheet: Identifiable {
        let id = UUID()
        let owner: UUID
    }

    @Published private(set) var sheet: Sheet?
    @Published private(set) var busy = false
    @Published private(set) var enabled = false
    @Published private(set) var note: String?
    @Published private(set) var pendingID: UUID?
    private var preview: XauSharePreview?
    private var deferred = false
    private var inbox: XauShareInbox?
    private weak var profile: XauProfile?
    private weak var directory: XauConversations?
    private var owner: UUID?
    private var ticket = UUID()
    private var job: Task<Void, Never>?
    private let lane = PairedLane("share.import")

    var available: Bool {
        guard let owner, owner == profile?.slotID, let access = directory?.access,
              profile?.isApproved(access) == true else { return false }
        return UIApplication.shared.applicationState == .active && UIApplication.shared.isProtectedDataAvailable
    }

    func lock() {
        ticket = UUID()
        job?.cancel()
        job = nil
        inbox?.revoke()
        inbox = nil
        profile = nil
        directory = nil
        owner = nil
        preview = nil
        pendingID = nil
        note = nil
        sheet = nil
        busy = false
        enabled = false
        deferred = false
    }

    func activate(profile: XauProfile, directory: XauConversations) {
        guard profile.allowsExternalInbox, XauShareInbox.isConfigured, let owner = profile.slotID, let access = directory.access,
              profile.isApproved(access) else { lock(); return }
        if self.owner != owner || self.profile !== profile || self.directory !== directory {
            lock()
            self.owner = owner
            self.profile = profile
            self.directory = directory
            self.enabled = profile.sharingEnabled
        }
        if enabled, sheet == nil, !deferred { configure(true) }
    }

    private func current(_ id: UUID) -> Bool { id == ticket && !Task.isCancelled && available }

    func configure(_ next: Bool) {
        guard !busy, available, let owner, let profile, sheet == nil || pendingID == nil else { return }
        busy = true
        note = nil
        let id = ticket
        job = Task { @MainActor in
            defer {
                if id == ticket { busy = false; job = nil; enabled = profile.sharingEnabled }
            }
            do {
                let box = try await profile.shareInbox(for: owner, enabled: next, existing: inbox)
                guard current(id) else {
                    box?.revoke()
                    if id == ticket { inbox = nil }
                    return
                }
                inbox = box
                deferred = false
                guard let box else { return }
                guard let item = try await lane.run({ try box.next() }) else {
                    if current(id) { note = "Não há partilhas pendentes."; sheet = nil }
                    return
                }
                guard current(id) else { return }
                let prepared = try? await XauSharePreview.prepare(item, lane: lane)
                guard current(id) else { return }
                preview = prepared
                if prepared == nil { note = "Não foi possível preparar esta partilha. Continua guardada neste dispositivo." }
                pendingID = item.id
                if sheet == nil { sheet = Sheet(owner: owner) }
            } catch {
                guard current(id) else { return }
                note = (error as? XauIdentityIssue)?.message ?? "Não foi possível aceder às partilhas. Tenta novamente."
            }
        }
    }

    func content(for selection: Sheet) -> XauSharePreview? {
        guard available, selection.owner == owner, selection.id == sheet?.id,
              pendingID == preview?.item.id else { return nil }
        return preview
    }

    func later() {
        guard !busy else { return }
        deferred = pendingID != nil
        if deferred { note = "Tens uma partilha pendente." }
        preview = nil
        pendingID = nil
        sheet = nil
    }

    private func completed(_ message: String) {
        preview = nil
        pendingID = nil
        note = message
    }

    func discard(_ selection: Sheet) {
        guard !busy, available, selection.id == sheet?.id, let inbox, let pendingID else { return }
        busy = true
        let id = ticket
        job = Task { @MainActor in
            defer { if id == ticket { busy = false; job = nil } }
            do {
                try await lane.run { try inbox.discard(pendingID) }
                if current(id) { completed("Partilha eliminada.") }
            } catch {
                if current(id) { note = "Não foi possível eliminar a partilha." }
            }
        }
    }

    func send(_ selection: Sheet, to chat: PairedConversation, session: ConversationBookmark) {
        guard !busy, let preview = content(for: selection), let inbox, let directory, !directory.restoring,
              directory.sessions.contains(where: { $0 === chat }),
              chat.canImport(preview, owner: selection.owner, session: session) else { return }
        busy = true
        let id = ticket
        job = Task { @MainActor in
            defer { if id == ticket { busy = false; job = nil } }
            guard current(id), !directory.restoring, directory.sessions.contains(where: { $0 === chat }) else { return }
            do {
                try await chat.sendShare(preview, owner: selection.owner, session: session, inbox: inbox)
                if id == ticket { completed("Mensagem guardada na fila de envio.") }
            } catch {
                guard id == ticket else { return }
                switch error as? XauShareCommit {
                case .uncertain:
                    completed("Não foi possível confirmar o envio. Verifica o histórico antes de repetir.")
                case .unavailable:
                    completed("Não foi possível repor a partilha. Volta a partilhar a partir da aplicação de origem.")
                case .restored:
                    completed("O envio não foi concluído. A partilha voltou à caixa para nova confirmação.")
                default:
                    completed("O envio não começou. Verifica as partilhas pendentes.")
                }
            }
        }
    }
}
