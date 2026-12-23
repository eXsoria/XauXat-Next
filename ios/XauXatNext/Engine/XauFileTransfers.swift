import Combine
import Foundation

/// Keep polling off the lane that is waiting for the Tor connection.
/// A cancellation request never substitutes for the result of the transfer.
@MainActor
final class XauFileTransfers: ObservableObject {
    @Published private(set) var progress: AttachmentProgress?
    private let control = PairedLane("file-control")
    private var reservation: UUID?
    private weak var client: PairedEngine?

    func reset() {
        reservation = nil
        client = nil
        progress = nil
    }

    func run<Value: Sendable>(engine: PairedEngine, lane: PairedLane, upload: Bool,
                              _ work: @escaping @Sendable (UUID) throws -> Value) async throws -> Value {
        guard reservation == nil, !Task.isCancelled else { throw PairedFailure.closed }
        let id = UUID()
        reservation = id
        defer { if reservation == id { reset() } }
        try await control.run { try engine.beginTransfer(id) }
        guard reservation == id, !Task.isCancelled else {
            _ = try? await control.run { try engine.cancelTransfer(id) }
            throw CancellationError()
        }
        client = engine
        progress = AttachmentProgress(id: id, upload: upload)
        let monitor = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 300_000_000) } catch { return }
                guard let self, self.reservation == id else { return }
                guard let next = try? await self.control.run({ try engine.transferProgress(id) }) else { return }
                guard self.reservation == id, !Task.isCancelled else { return }
                if self.progress?.report != next { self.progress?.update(next, for: id) }
            }
        }
        defer { monitor.cancel() }
        return try await withTaskCancellationHandler {
            try await lane.run {
                // This also releases a reservation if validation or encoding
                // failed in Swift and the actual file command never started.
                defer { _ = try? engine.cancelTransfer(id) }
                return try work(id)
            }
        } onCancel: { [weak self] in
            Task { @MainActor in self?.cancel(id) }
        }
    }

    func cancel(_ id: UUID) {
        guard reservation == id, let engine = client, progress?.requestCancel(id) == true else { return }
        Task { [weak self, control] in
            let accepted = try? await control.run { try engine.cancelTransfer(id) }
            guard let self, self.reservation == id, accepted != true else { return }
            self.progress?.cancellationUnavailable(id, late: accepted == false)
        }
    }
}
