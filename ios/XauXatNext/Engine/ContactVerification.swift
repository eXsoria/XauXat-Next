import Foundation

/// Keep the code in the active comparison screen. The conversation keeps
/// the committed mark only. It never uses the code as a contact identifier.
struct ContactVerification: Sendable, Equatable {
    static let capacity = 93
    let code: String

    init(buffer: Data, size: Int64) throws {
        guard size > 0, size <= Int64(Self.capacity), size <= Int64(buffer.count),
              let value = String(data: buffer.prefix(Int(size)), encoding: .ascii),
              let digits = try? XauInviteQR.single([value], for: .verification) else {
            throw PairedFailure.invalid
        }
        let groups = value.split(separator: " ", omittingEmptySubsequences: false)
        guard groups.dropLast().allSatisfy({ $0.utf8.count == 5 }),
              let last = groups.last, (1...5).contains(last.utf8.count),
              groups.joined() == digits else { throw PairedFailure.invalid }
        code = value
    }

    // Same four groups per line as the 0.0.1 comparison and share sheet.
    // The QR itself contains the original, unwrapped text.
    var lines: String {
        let groups = code.split(separator: " ")
        return stride(from: 0, to: groups.count, by: 4).map { offset in
            groups.dropFirst(offset).prefix(4).joined(separator: " ")
        }.joined(separator: "\n")
    }

    enum Action: Sendable {
        case scanned(String)
        case compared
        case remove

        var verifying: Bool {
            if case .remove = self { return false }
            return true
        }
    }

    enum Issue: Error, Equatable {
        case mismatch, unavailable, closed
    }

    /// A concurrent incoming-message poll supersedes an older read. Its
    /// result may still be queued. Only repeat the read, never the command.
    @MainActor static func afterCommit(_ action: Action,
                                       reload: () async throws -> PairedSnapshot?,
                                       current: () -> PairedSnapshot?) async throws {
        while true {
            let applied = try await reload()
            guard !Task.isCancelled, let view = current(), view.phase == .active else {
                throw Issue.closed
            }
            if view.verified == action.verifying { return }
            guard applied == nil else { throw Issue.unavailable }
            // A nil result is transient only in the same live session.
            await Task.yield()
            guard !Task.isCancelled, current()?.phase == .active else { throw Issue.closed }
        }
    }

    func request(_ action: Action, snapshot: PairedSnapshot?) throws -> [String: String] {
        guard let snapshot, snapshot.phase == .active, snapshot.verified != action.verifying else {
            throw Issue.closed
        }
        switch action {
        case .scanned(let raw):
            // Use the *other* endpoint's input. Never substitute our own
            // code when decoding fails or when the two values disagree.
            guard let digits = try? XauInviteQR.single([raw], for: .verification),
                  digits == code.replacingOccurrences(of: " ", with: "") else { throw Issue.mismatch }
            return ["op": "verify", "code": digits]
        case .compared: return ["op": "verify", "code": code]
        case .remove: return ["op": "unverify", "code": code]
        }
    }
}
