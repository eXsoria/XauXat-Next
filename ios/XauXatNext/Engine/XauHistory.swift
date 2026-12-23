import Foundation
import UIKit

/// A short-lived foreground capability. The view owner must also discard its
/// own message strings on lock, logout and profile changes.
@MainActor
final class XauHistory: NSObject {
    // Both direct snapshots and the v2 bridge read the same two bounded
    // XDL tables. A snapshot can include all the rows in both directions.
    nonisolated static let rowsPerDirection = 1_024
    nonisolated static let maximumRows = 2 * rowsPerDirection
    enum State: UInt8, Sendable {
        case received = 0, queued, sending, uncertain, rejected, accepted, delivered, read
    }

    struct Message: Sendable {
        // IDs are scoped by direction. Never use id alone as the SwiftUI key.
        let id: Data
        let text: String
        let state: State
        var live = false
        var liveFinishing = false
        var edited = false
        var editPending = false
        var editableUntil: Date?
        var previous: [String] = []
        var previousTruncated = false
        var quote: ConversationQuote?
        var forwarded = false
        var createdAt: Date?
        var reactions = ConversationReactions()
        var markedDeleted = false
        var deletePending = false
        var disconnected = false
        var timed: ConversationTimed?
        var attachment: ConversationAttachment?
        var webPreview: XauWebPreview?
    }

    enum Failure: Error, Equatable {
        case locked, unavailable, exists, invalid, busy, refreshRequired

        init(code: Int64) {
            switch code {
            case -1: self = .invalid
            case -3: self = .busy
            case -6: self = .refreshRequired
            case -7: self = .exists
            default: self = .unavailable
            }
        }
    }

    private let scope: HistoryScope
    private var access: HistoryAccess?

    init(environment: UUID, profile: UUID, conversation: UUID) {
        scope = HistoryScope(environment: environment, profile: profile, conversation: conversation)
        super.init()
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification,
                     UIApplication.protectedDataWillBecomeUnavailableNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(willLock(_:)), name: name, object: nil)
        }
    }

    /// Call only after the current environment and profile have been unlocked.
    func unlock() throws {
        guard isForeground else {
            lock()
            throw Failure.locked
        }
        if access == nil { access = HistoryAccess() }
    }

    @objc private func willLock(_ notification: Notification) { lock() }

    func lock() {
        access?.revoke()
        access = nil
    }

    private var isForeground: Bool {
        UIApplication.shared.applicationState == .active && UIApplication.shared.isProtectedDataAvailable
    }

    func create() async throws {
        _ = try await perform(.create)
    }

    func messages() async throws -> [Message] {
        try await perform(.read)
    }

    /// Success means queued locally. On interruption refresh before deciding
    /// what happened, never enqueue the same text automatically.
    func enqueue(_ text: String) async throws {
        guard !text.isEmpty, text.utf8.count <= 13380 else { throw Failure.invalid }
        _ = try await perform(.enqueue(text))
    }

    private func perform(_ action: HistoryAction) async throws -> [Message] {
        guard let token = access, isForeground else { throw Failure.locked }
        let rows: [Message]
        do {
            rows = try await HistoryWorker.shared.run(action, scope: scope, token: token)
        } catch let failure as Failure {
            throw failure
        } catch {
            // Filesystem errors can include the private path.
            throw Failure.unavailable
        }
        guard access === token, isForeground, !Task.isCancelled else {
            throw action.mutates ? Failure.refreshRequired : Failure.locked
        }
        return rows
    }
}

private enum HistoryAction: Sendable {
    case create, read, enqueue(String)
    var mutates: Bool {
        if case .read = self { return false }
        return true
    }
}

/// Revocation must not wait on a disk or Keychain operation. The only shared
/// mutable value is guarded by the mutex. A revoked token is never reused.
private final class HistoryAccess: @unchecked Sendable {
    private let mutex = NSLock()
    private var active = true

    func revoke() {
        mutex.lock()
        active = false
        mutex.unlock()
    }

    func check() throws {
        mutex.lock()
        defer { mutex.unlock() }
        guard active, !Task.isCancelled else { throw XauHistory.Failure.locked }
    }
}

/// No await while a Rust handle is open. Serializes creation and reopening
/// across views and closes every handle before returning to the UI.
private actor HistoryWorker {
    static let shared = HistoryWorker()
    typealias Failure = XauHistory.Failure

    func run(_ action: HistoryAction, scope: HistoryScope, token: HistoryAccess) throws -> [XauHistory.Message] {
        try token.check()
        let creating: Bool
        if case .create = action { creating = true } else { creating = false }
        var key: Data
        let directory: URL
        if creating {
            key = try scope.provisionKey()
        } else {
            key = try scope.loadKey()
        }
        defer { key.resetBytes(in: 0..<key.count) }
        try token.check()
        directory = try scope.prepareDirectory(creating: creating)
        let path = Array(directory.path.utf8)
        try token.check()
        let handle = key.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            xau_v2_open(creating ? 1 : 0, path, path.count,
                        bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, scope.bytes, scope.bytes.count)
        }
        guard handle > 0 else { throw Failure(code: handle) }
        defer { _ = xau_v2_close(handle) }

        // Finish a previously interrupted creation before exposing any rows
        // or allowing the first write. This also covers a direct enqueue on
        // restart without an intervening read.
        try protectCurrent(in: directory)
        try scope.finishCreation()
        switch action {
        case .create:
            return []
        case .enqueue(let text):
            let utf8 = Array(text.utf8)
            try token.check()
            let result = xau_v2_enqueue(handle, utf8, utf8.count)
            guard result == 0 else { throw Failure(code: result) }
            try protectCurrent(in: directory)
            return []
        case .read:
            return try read(handle, token: token)
        }
    }

    // Rust may have atomically replaced the file (even while recovering an
    // interrupted send). Failure after commit requires a refresh, not a resend.
    private func protectCurrent(in directory: URL) throws {
        do {
            let path = directory.appendingPathComponent("current").path
            try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete],
                                                   ofItemAtPath: path)
        } catch {
            throw Failure.refreshRequired
        }
    }

    private func read(_ handle: Int64, token: HistoryAccess) throws -> [XauHistory.Message] {
        let count = xau_v2_count(handle)
        guard (0...Int64(XauHistory.maximumRows)).contains(count) else { throw Failure(code: count) }
        var rows: [XauHistory.Message] = []
        var bytes = [UInt8](repeating: 0, count: Int(XAU_V2_ROW_CAPACITY))
        defer { bytes.withUnsafeMutableBufferPointer { $0.update(repeating: 0) } }
        for index in 0..<count {
            try token.check()
            let size = bytes.withUnsafeMutableBufferPointer {
                xau_v2_read(handle, index, $0.baseAddress, $0.count)
            }
            guard size > 17, size <= Int64(bytes.count),
                  let state = XauHistory.State(rawValue: bytes[0]),
                  let text = String(bytes: bytes[17..<Int(size)], encoding: .utf8) else {
                throw Failure(code: size)
            }
            rows.append(.init(id: Data(bytes[1...16]), text: text, state: state))
        }
        return rows
    }
}
