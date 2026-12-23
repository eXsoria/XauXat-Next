import Foundation

/// One transfer per catalogue. The owner of a view is responsible for
/// checking its route before presentation and revoking it at dismissal.
@MainActor
final class XauCatalogueFiles {
    let transfers = XauFileTransfers()
    private let lane = PairedLane("catalogue.files")
    private var active: (room: XauCatalogueQueue, permit: ProfilePermit)?

    func isActive(in room: XauCatalogueQueue) -> Bool { active?.room == room }

    private func start(_ room: XauCatalogueQueue) throws -> ProfilePermit {
        guard active == nil, !Task.isCancelled else { throw PairedFailure.closed }
        let permit = ProfilePermit()
        active = (room, permit)
        return permit
    }

    func cancel(_ room: XauCatalogueQueue? = nil) {
        guard let active, room == nil || room == active.room else { return }
        active.permit.revoke()
        if let attempt = transfers.progress { transfers.cancel(attempt.id) }
        // Also invalidates a transfer still waiting for transfer_begin.
        transfers.reset()
        self.active = nil
    }

    func send(_ file: XauPickedAttachment, caption: String, to room: XauCatalogueQueue, as name: String,
              engine: PairedEngine, verify: @escaping @Sendable () throws -> Void) async throws {
        let permit = try start(room)
        defer { if active?.permit === permit { active = nil } }
        try await transfers.run(engine: engine, lane: lane, upload: true) { transfer in
            try permit.check()
            try verify()
            let request = try room.upload(file, caption: caption, as: name, transfer: transfer)
            try engine.sendRoomFile(request) {
                try permit.check()
                try verify()
            }
        }
    }

    func receive(_ row: GroupResponse.Row, in room: XauCatalogueQueue, engine: PairedEngine,
                 verify: @escaping @Sendable () throws -> Void) async throws -> Data {
        let permit = try start(room)
        defer { if active?.permit === permit { active = nil } }
        let data = try await transfers.run(engine: engine, lane: lane, upload: false) { transfer in
            try engine.roomFile(row, in: room, transfer: transfer) {
                try permit.check()
                try verify()
            }
        }
        try permit.check()
        try verify()
        try Task.checkCancellation()
        return data
    }
}
