import CryptoKit
import Darwin
import Foundation

/// One sidecar inside the history's protected, backup-excluded directory.
/// Only editable text and explicitly rejected text are durable.
struct ConversationDraft: Sendable {
    private struct Contents: Codable {
        let text: String
        let rejected: String?
    }

    private static let limit = 512 * 1024
    private let file: URL
    private let key: SymmetricKey
    // A reopen can use a new store before the old autosave completes.
    // Enqueue retirement behind writes from all instances.
    private static let writes = DispatchQueue(label: "pt.exsoria.xauxat.next.draft", qos: .userInitiated)

    // Called off the main thread, after the engine has prepared the directory.
    init(identity: DirectIdentity) throws {
        let scope = HistoryScope(environment: identity.environment, profile: identity.profile,
                                 conversation: identity.conversation, paired: true)
        var secret = try scope.loadKey()
        defer { secret.resetBytes(in: 0..<secret.count) }
        try self.init(directory: scope.directory(), secret: secret, scope: scope.bytes)
    }

    init(directory: URL, secret: Data, scope: [UInt8]) throws {
        guard secret.count == 32, scope.count == 48 else { throw PairedFailure.invalid }
        file = directory.appendingPathComponent("composer-v1")
        key = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret),
                                    salt: Data(scope), info: Data("xauxat.next.paired.draft.v1".utf8),
                                    outputByteCount: 32)
    }

    func restore() throws -> ConversationInput {
        let data: Data
        do {
            let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
            guard attrs[.type] as? FileAttributeType == .typeRegular,
                  let size = attrs[.size] as? NSNumber, size.uint64Value <= UInt64(Self.limit) else {
                throw PairedFailure.invalid
            }
            data = try Data(contentsOf: file)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return ConversationInput()
        }
        return try restoreProtectedCopy(data)
    }

    func restoreProtectedCopy(_ data: Data) throws -> ConversationInput {
        let box = try AES.GCM.SealedBox(combined: data)
        var bytes = try AES.GCM.open(box, using: key)
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        let contents = try JSONDecoder().decode(Contents.self, from: bytes)
        return ConversationInput(text: contents.text, rejected: contents.rejected)
    }

    // A write failure must not keep an editable plaintext copy in a closed
    // destination. A temporary copy may be larger than the file budget.
    func protectedCopy(_ input: ConversationInput) throws -> Data {
        var bytes = try JSONEncoder().encode(Contents(text: input.text, rejected: input.rejected))
        defer { bytes.resetBytes(in: 0..<bytes.count) }
        guard let data = try AES.GCM.seal(bytes, using: key).combined else { throw PairedFailure.full }
        return data
    }

    private func seal(_ input: ConversationInput) throws -> Data {
        guard input.text.utf8.count <= Self.limit else { throw PairedFailure.full }
        let data = try protectedCopy(input)
        guard data.count <= Self.limit else { throw PairedFailure.full }
        return data
    }

    /// Only ciphertext enters the queue. A mandatory checkpoint is ordered
    /// after any earlier autosave, even if it is still writing.
    func autosave(_ input: ConversationInput, completion: @escaping @MainActor @Sendable (Bool) -> Void) throws {
        let data = try seal(input)
        Self.writes.async { [file] in
            let success = (try? data.write(to: file, options: [.atomic, .completeFileProtection])) != nil
            DispatchQueue.main.async { completion(success) }
        }
    }

    func checkpoint(_ input: ConversationInput) throws {
        try Self.writes.sync {
            let data = try seal(input)
            try data.write(to: file, options: [.atomic, .completeFileProtection])
        }
    }

    /// Only after the authenticated terminal state, never on a failed or
    /// uncertain delete command. Unlink only this exact sidecar.
    func discardForDeletedContact() throws {
        try Self.writes.sync {
            guard unlink(file.path) == 0 || errno == ENOENT else { throw PairedFailure.unavailable }
        }
    }
}
