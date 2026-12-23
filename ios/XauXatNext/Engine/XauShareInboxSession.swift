import CryptoKit
import Foundation
import Security

extension XauShareInbox {
    /// Called only with an authenticated profile. The profile key and salt
    /// are used here and are never retained by the session or the App Group.
    static func activate(owner: UUID, key: SymmetricKey, salt: Data) throws -> Self {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        return try activate(owner: owner, key: key, salt: salt, root: folder(),
                            privateRoot: support.appendingPathComponent("XauNextShareKeys-v1", isDirectory: true))
    }

    static func activate(owner: UUID, key: SymmetricKey, salt: Data, root: URL, privateRoot: URL) throws -> Self {
        try Task.checkCancellation()
        try Store.directory(privateRoot, create: true)
        try Store.directory(root, create: true)
        return try Store.coordinate(root) {
            let secret = try privateKey(owner: owner, key: key, salt: salt, directory: privateRoot)
            guard let publicKey = SecKeyCopyPublicKey(secret),
                  let bytes = SecKeyCopyExternalRepresentation(publicKey, nil) as Data?,
                  SecKeyIsAlgorithmSupported(secret, .decrypt, algorithm) else { throw Failure.unavailable }
            let marker = Marker(epoch: UUID(), publicKey: bytes)
            _ = try marker.encryptionKey()
            let target = Destination(root: root, marker: marker)
            try Store.directory(target.pending, create: true)
            try Task.checkCancellation()
            try Store.write(Store.encode(marker), to: markerURL(root))
            return Self(session: Recipient(target: target, secret: secret))
        }
    }

    /// The private counterpart must survive a locked or terminated app.
    /// Keep only a profile-wrapped copy inside the main app's protected container.
    private static func privateKey(owner: UUID, key: SymmetricKey, salt: Data, directory: URL) throws -> SecKey {
        let context = Data("pt.exsoria.xauxat.next.share.v1/\(owner.uuidString)".utf8)
        let wrapping = HKDF<SHA256>.deriveKey(inputKeyMaterial: key, salt: salt, info: context, outputByteCount: 32)
        let url = directory.appendingPathComponent(owner.uuidString)
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits: 256
        ]
        let encrypted: Data
        do {
            encrypted = try Store.read(url, limit: 1024)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            guard let secret = SecKeyCreateRandomKey(attributes as CFDictionary, nil),
                  let bytes = SecKeyCopyExternalRepresentation(secret, nil) as Data?,
                  let sealed = try AES.GCM.seal(bytes, using: wrapping, authenticating: context).combined
            else { throw Failure.unavailable }
            try Store.write(sealed, to: url)
            return secret
        }
        let bytes = try AES.GCM.open(AES.GCM.SealedBox(combined: encrypted), using: wrapping, authenticating: context)
        var importing = attributes
        importing[kSecAttrKeyClass] = kSecAttrKeyClassPrivate
        guard let secret = SecKeyCreateWithData(bytes as CFData, importing as CFDictionary, nil) else {
            throw Failure.unavailable
        }
        return secret
    }

    func next() throws -> XauSharedItem? { try session.next() }
    func consume(_ id: UUID) throws -> XauSharedItem { try session.consume(id) }
    func retry(_ item: XauSharedItem) throws { try session.retry(item) }
    func finish(_ id: UUID) { session.finish(id) }
    func discard(_ id: UUID) throws { try session.discard(id) }
    func deactivate() throws { try session.deactivate() }
    func revoke() { session.revoke() }

    /// The file coordinator serializes transactions across app and extensions.
    /// The lock revokes every copy of a session without waiting for decryption.
    private final class Recipient: XauShareSession, @unchecked Sendable {
        private let target: Destination
        private let lock = NSLock()
        private var secret: SecKey?
        private var reviewed: (id: UUID, digest: SHA256.Digest)?
        private var consumed: (id: UUID, sealed: Data)?

        init(target: Destination, secret: SecKey) {
            self.target = target
            self.secret = secret
        }

        func revoke() {
            lock.lock()
            defer { lock.unlock() }
            secret = nil
            reviewed = nil
            consumed = nil
        }

        private func authorized<T>(_ operation: (SecKey) throws -> T) throws -> T {
            lock.lock()
            defer { lock.unlock() }
            guard let secret else { throw Failure.unavailable }
            return try operation(secret)
        }

        private func transaction<T>(_ operation: (SecKey) throws -> T) throws -> T {
            try Store.coordinate(target.root) {
                try Task.checkCancellation()
                let key = try authorized { $0 }
                try target.checkCurrent()
                return try operation(key)
            }
        }

        func deactivate() throws {
            try transaction { _ in
                try authorized { _ in
                    try FileManager.default.removeItem(at: markerURL(target.root))
                }
            }
            revoke()
        }

        private func open(_ sealed: Data, id: UUID, using key: SecKey) throws -> XauSharedItem {
            guard let bytes = SecKeyCreateDecryptedData(key, algorithm, sealed as CFData, nil) as Data?,
                  let item = try? PropertyListDecoder().decode(XauSharedItem.self, from: bytes),
                  item.id == id else { throw Failure.invalid }
            try item.validate()
            return item
        }

        func next() throws -> XauSharedItem? {
            try transaction { key in
                var entries: [(url: URL, created: Date)] = []
                for url in try target.entries() {
                    let metadata = try url.resourceValues(forKeys: [.creationDateKey])
                    entries.append((url, metadata.creationDate ?? Date.distantPast))
                }
                entries.sort { lhs, rhs in
                    if lhs.created != rhs.created { return lhs.created < rhs.created }
                    return lhs.url.lastPathComponent < rhs.url.lastPathComponent
                }
                for (file, _) in entries {
                    guard let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent) else { continue }
                    guard let data = try? Store.read(file, limit: sealedLimit) else { continue }
                    // One damaged envelope must not hide valid later arrivals.
                    guard let item = try? open(data, id: id, using: key) else { continue }
                    let digest = SHA256.hash(data: data)
                    try Task.checkCancellation()
                    try authorized { _ in reviewed = (id, digest) }
                    return item
                }
                guard entries.isEmpty else { throw Failure.invalid }
                return nil
            }
        }

        /// A network operation may start only after this removal has succeeded.
        /// Compare the exact reviewed ciphertext even when the ID is unchanged.
        func consume(_ id: UUID) throws -> XauSharedItem {
            try transaction { key in
                try Store.directory(target.pending, create: false)
                let file = target.file(id)
                let data = try Store.read(file, limit: sealedLimit)
                let digest = SHA256.hash(data: data)
                let item = try open(data, id: id, using: key)
                try Task.checkCancellation()
                try authorized { _ in
                    guard reviewed?.id == id, reviewed?.digest == digest else { throw Failure.invalid }
                    try FileManager.default.removeItem(at: file)
                    reviewed = nil
                    consumed = (id, data)
                }
                return item
            }
        }

        /// Only after a definite refusal, never after an uncertain submission.
        /// The one-use receipt contains only the original encrypted bytes.
        func retry(_ item: XauSharedItem) throws {
            try transaction { key in
                let data = try authorized { _ -> Data in
                    guard let consumed, consumed.id == item.id else { throw Failure.invalid }
                    return consumed.sealed
                }
                guard try open(data, id: item.id, using: key) == item else { throw Failure.invalid }
                let entries = try target.entries()
                let file = target.file(item.id)
                // Allow a single retry even if a concurrent deposit used the free slot.
                guard entries.count <= capacity, !entries.contains(where: { $0.lastPathComponent == file.lastPathComponent })
                else { throw Failure.full }
                try Task.checkCancellation()
                try authorized { _ in
                    guard consumed?.id == item.id else { throw Failure.invalid }
                    try Store.write(data, to: file)
                    consumed = nil
                }
            }
        }

        func finish(_ id: UUID) {
            lock.lock()
            defer { lock.unlock() }
            if consumed?.id == id { consumed = nil }
        }

        func discard(_ id: UUID) throws {
            _ = try consume(id)
            finish(id)
        }
    }
}
