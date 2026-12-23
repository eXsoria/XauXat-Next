import Combine
import Foundation
import UIKit

struct AddressApproval: Sendable {
    let owner: UUID
    let request: String
    let source: PairedEngine
    let permit: ProfilePermit
}

/// Reuses the account catalogue and its Tor route. A public address never
/// occupies a direct slot until an individual request is accepted.
@MainActor
final class XauAddressInbox: ObservableObject {
    @Published private(set) var owner: UUID?
    @Published private(set) var status: AddressInbox?
    @Published private(set) var connected = false
    @Published private(set) var busy = false
    @Published private(set) var warning: String?
    @Published private(set) var receivingIssue = false

    private let local = PairedLane("address.local")
    private let incoming = PairedLane("address.incoming")
    private let outgoing = PairedLane("address.outgoing")
    private weak var engine: PairedEngine?
    private var worker: Task<Void, Never>?
    private var receipt = UUID()
    private var revision = UUID()
    private var permit = ProfilePermit()

    private var foreground: Bool {
        UIApplication.shared.applicationState == .active && UIApplication.shared.isProtectedDataAvailable
    }

    func bind(_ next: PairedEngine, owner: UUID) {
        guard engine !== next || self.owner != owner else { return }
        lock()
        self.owner = owner
        engine = next
        Task { [weak self] in await self?.reload() }
    }

    func lock() {
        permit.revoke()
        permit = ProfilePermit()
        revision = UUID()
        stop()
        engine = nil
        owner = nil
        status = nil
        connected = false
        busy = false
        warning = nil
        receivingIssue = false
    }

    func setConnected(_ value: Bool) {
        connected = value
        if !value { stop() } else { start() }
    }

    func reload(clearWarning: Bool = false) async {
        guard let engine, foreground else { return }
        if clearWarning { warning = nil }
        let current = UUID()
        revision = current
        do {
            let value = try await local.run { try engine.addressStatus() }
            guard current == revision, engine === self.engine else { return }
            status = value
            if warning == unreadable { warning = nil }
            if value.phase == .active { start() } else { stop() }
        } catch {
            guard current == revision, engine === self.engine else { return }
            stop()
            status = nil
            warning = unreadable
        }
    }

    private let unreadable = "Não foi possível abrir os pedidos. Volta a tentar."

    func requestAvailable(_ id: String, owner: UUID) -> Bool {
        self.owner == owner && !busy && status?.request(id) != nil
    }

    func change(_ change: AddressInbox.Change, as owner: UUID) async {
        guard self.owner == owner, foreground, let engine, !busy,
              let command = status?.command(for: change) else { return }
        busy = true
        warning = nil
        defer { if self.engine === engine { busy = false } }
        do {
            let permit = self.permit
            let result = try await outgoing.run {
                try permit.check()
                return try engine.addressCommand(command)
            }
            guard self.engine === engine, self.owner == owner else { return }
            guard result == 0 else { throw PairedFailure.uncertain }
            await reload()
            if case let .delete(id) = change, self.engine === engine, connected, foreground,
               let revoke = status?.command(for: .revoke(id)) {
                let result = try await outgoing.run {
                    try permit.check()
                    return try engine.addressCommand(revoke)
                }
                guard self.engine === engine else { return }
                guard result == 0 else { throw PairedFailure.uncertain }
                await reload()
            }
        } catch {
            guard self.engine === engine else { return }
            warning = "Não foi possível concluir o pedido. Confirma o estado do endereço e volta a tentar."
            await reload()
        }
    }

    func accept(_ id: String, as owner: UUID, using chat: PairedConversation,
                session: ConversationBookmark, name: String, approved: [String: String]) async -> Bool {
        guard self.owner == owner, foreground, let engine, connected, !busy,
              status?.request(id) != nil else { return false }
        busy = true
        warning = nil
        defer { if self.engine === engine { busy = false } }
        let approval = AddressApproval(owner: owner, request: id, source: engine, permit: permit)
        let result = await chat.acceptAddress(approval, name: name, approved: approved, session: session)
        guard engine === self.engine else { return false }
        await reload()
        return result && engine === self.engine
    }

    private func stop() {
        receipt = UUID()
        worker?.cancel()
        worker = nil
        receivingIssue = false
    }

    private func start() {
        guard worker == nil, connected, status?.phase == .active, let engine else { return }
        let ticket = receipt
        worker = Task { [weak self, weak engine] in
            while !Task.isCancelled {
                guard let self, let engine, self.engine === engine, self.receipt == ticket else { return }
                if self.foreground, !self.busy, (self.status?.requests.count ?? 32) < 32 {
                    do {
                        let result = try await self.incoming.run { try engine.addressCommand(["op": "address_poll"]) }
                        guard self.receipt == ticket else { return }
                        self.receivingIssue = false
                        // Display only durable requests. An ACK may also
                        // acknowledge an invalid or duplicate delivery.
                        if result == 0 { await self.reload(); continue }
                    } catch {
                        guard self.receipt == ticket else { return }
                        self.receivingIssue = true
                        // The request may already be durable if ACK failed.
                        await self.reload()
                    }
                }
                try? await Task.sleep(nanoseconds: self.receivingIssue ? 5_000_000_000 : 1_000_000_000)
            }
        }
    }
}
