import CryptoKit
import Darwin
import Foundation

/// One encrypted sidecar in the conversation's protected, backup-excluded
/// history directory. No photo, file name or style enters a contact profile.
actor ConversationThemeStore {
    static let shared = ConversationThemeStore()

    struct Access: Sendable {
        let owner: UUID
        let identity: DirectIdentity
        let permit: ProfilePermit

        func check() throws {
            try Task.checkCancellation()
            try permit.check()
        }
    }

    private struct Store {
        let file: URL
        private let scope: HistoryScope
        private let context: Data

        init(owner: UUID, identity: DirectIdentity) throws {
            scope = HistoryScope(environment: identity.environment, profile: identity.profile,
                                 conversation: identity.conversation, paired: true)
            context = ConversationTheme.context(owner: owner, history: scope.bytes)
            let suffix = SHA256.hash(data: context).map { String(format: "%02x", $0) }.joined()
            file = try scope.directory().appendingPathComponent("theme-v1-" + suffix)
        }

        func key() throws -> SymmetricKey {
            var bytes = try scope.loadKey()
            defer { bytes.resetBytes(in: 0..<bytes.count) }
            return HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: bytes),
                                         salt: Data(scope.bytes), info: context, outputByteCount: 32)
        }

        func read() throws -> ConversationTheme {
            let data: Data
            do {
                let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
                guard attributes[.type] as? FileAttributeType == .typeRegular,
                      let size = attributes[.size] as? NSNumber,
                      size.uint64Value <= UInt64(ConversationTheme.recordLimit + 28) else {
                    throw ConversationTheme.Failure.invalid
                }
                data = try Data(contentsOf: file)
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
                return ConversationTheme()
            }
            let box = try AES.GCM.SealedBox(combined: data)
            var clear = try AES.GCM.open(box, using: key())
            defer { clear.resetBytes(in: 0..<clear.count) }
            return try ConversationTheme.decode(clear)
        }

        func remove() throws {
            guard unlink(file.path) == 0 || errno == ENOENT else { throw PairedFailure.unavailable }
        }
    }

    func read(_ access: Access) throws -> ConversationTheme {
        try access.check()
        let value = try Store(owner: access.owner, identity: access.identity).read()
        try access.check()
        return value
    }

    func save(_ value: ConversationTheme, replacing expected: ConversationTheme, in access: Access) throws {
        try access.check()
        let store = try Store(owner: access.owner, identity: access.identity)
        guard try store.read() == expected else { throw ConversationTheme.Failure.changed }
        if value == ConversationTheme() {
            try access.check()
            try store.remove()
        } else {
            var clear = try value.encoded()
            defer { clear.resetBytes(in: 0..<clear.count) }
            guard let data = try AES.GCM.seal(clear, using: store.key()).combined else {
                throw ConversationTheme.Failure.invalid
            }
            try access.check()
            try data.write(to: store.file, options: [.atomic, .completeFileProtection])
        }
    }

    // The session has already been revoked by the terminal deletion. This
    // actor serializes the unlink after any write already in progress.
    func discard(owner: UUID, identity: DirectIdentity) throws {
        try Store(owner: owner, identity: identity).remove()
    }
}
