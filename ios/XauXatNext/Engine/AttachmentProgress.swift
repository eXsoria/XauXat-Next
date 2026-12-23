import Foundation

/// One reservation for exactly one attempt. Repeating an attachment always
/// asks the engine for a fresh reservation, even if the same row is opened.
struct AttachmentProgress: Identifiable, Equatable, Sendable {
    enum Phase: String, Decodable, Sendable {
        case preparing, transferring, cancelling, committing
    }

    struct Report: Equatable, Decodable, Sendable {
        let completed: UInt32
        let total: UInt32
        let phase: Phase
    }

    let id: UUID
    let upload: Bool
    private(set) var report = Report(completed: 0, total: 0, phase: .preparing)
    private(set) var requested = false

    var canCancel: Bool {
        !requested && (report.phase == .preparing || report.phase == .transferring)
    }

    var phase: Phase {
        report.phase == .committing ? .committing : requested ? .cancelling : report.phase
    }

    var fraction: Double? {
        report.total == 0 ? nil : Double(report.completed) / Double(report.total)
    }

    mutating func update(_ next: Report, for transfer: UUID) {
        guard id == transfer, next.completed <= next.total, report.phase != .committing,
              report.phase != .cancelling || next.phase == .committing else { return }
        report = next
    }

    mutating func requestCancel(_ transfer: UUID) -> Bool {
        guard id == transfer, canCancel else { return false }
        requested = true
        return true
    }

    mutating func cancellationUnavailable(_ transfer: UUID, late: Bool) {
        guard id == transfer else { return }
        requested = false
        if late {
            report = Report(completed: report.completed, total: report.total, phase: .committing)
        }
    }
}
