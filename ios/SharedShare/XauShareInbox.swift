import CryptoKit
import Foundation
import Security

/// The app target alone implements this interface. The extension sees the
/// public destination and encrypted files, never a profile or its credentials.
protocol XauShareSession: Sendable {
    func next() throws -> XauSharedItem?
    func consume(_ id: UUID) throws -> XauSharedItem
    func retry(_ item: XauSharedItem) throws
    func finish(_ id: UUID)
    func discard(_ id: UUID) throws
    func deactivate() throws
    func revoke()
}

struct XauShareInbox: Sendable {
    enum Failure: Error { case unavailable, invalid, full }

    struct Destination: Equatable, Sendable {
        let root: URL
        let marker: Marker

        var pending: URL {
            let hash = SHA256.hash(data: marker.publicKey).map { String(format: "%02x", $0) }.joined()
            return root.appendingPathComponent(hash, isDirectory: true)
        }

        func file(_ id: UUID) -> URL {
            pending.appendingPathComponent(id.uuidString).appendingPathExtension("sealed")
        }

        func checkCurrent() throws {
            guard try Self.read(in: root) == self else { throw Failure.unavailable }
        }

        static func read(in root: URL) throws -> Self {
            let bytes = try Store.read(markerURL(root), limit: 1024)
            let marker = try PropertyListDecoder().decode(Marker.self, from: bytes)
            _ = try marker.encryptionKey()
            return Self(root: root, marker: marker)
        }

        func entries() throws -> [URL] {
            try Store.directory(pending, create: false)
            return try FileManager.default.contentsOfDirectory(at: pending,
                includingPropertiesForKeys: [.creationDateKey], options: [.skipsHiddenFiles]).filter {
                    $0.pathExtension == "sealed" && UUID(uuidString: $0.deletingPathExtension().lastPathComponent) != nil
                }
        }
    }

    struct Marker: Codable, Equatable, Sendable {
        let epoch: UUID
        let publicKey: Data

        func encryptionKey() throws -> SecKey {
            guard publicKey.count == 65,
                  let key = SecKeyCreateWithData(publicKey as CFData, [
                    kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom,
                    kSecAttrKeyClass: kSecAttrKeyClassPublic,
                    kSecAttrKeySizeInBits: 256
                  ] as CFDictionary, nil),
                  SecKeyIsAlgorithmSupported(key, .encrypt, algorithm) else { throw Failure.unavailable }
            return key
        }
    }

    let session: any XauShareSession
    static let algorithm = SecKeyAlgorithm.eciesEncryptionStandardVariableIVX963SHA256AESGCM
    static let sealedLimit = XauSharedItem.maxBytes + 64 * 1024
    static let capacity = 8

    static var isConfigured: Bool { container != nil }

    private static var container: URL? {
        guard let id = Bundle.main.object(forInfoDictionaryKey: "XauShareAppGroup") as? String,
              id.hasPrefix("group."), (7...255).contains(id.utf8.count),
              id.split(separator: ".", omittingEmptySubsequences: false).allSatisfy({ label in
                  !label.isEmpty && label.first != "-" && label.utf8.allSatisfy {
                      (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45
                  }
              }) else { return nil }
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id)
    }

    static func folder() throws -> URL {
        guard let container else { throw Failure.unavailable }
        return container.appendingPathComponent("XauXatNextShare-v1", isDirectory: true)
    }

    static func markerURL(_ root: URL) -> URL { root.appendingPathComponent("destination") }

    /// Check before touching any host data. Save checks this same epoch again.
    static func destination() throws -> Destination {
        try destination(in: folder())
    }

    static func destination(in root: URL) throws -> Destination {
        try Store.coordinate(root) {
            let target = try Destination.read(in: root)
            guard try target.entries().count < capacity else { throw Failure.full }
            return target
        }
    }

    /// Encryption happens in memory, outside the short inter-process commit.
    static func save(_ item: XauSharedItem, to target: Destination) throws {
        try Task.checkCancellation()
        try item.validate()
        let key = try target.marker.encryptionKey()
        let payload = try Store.encode(item)
        guard let sealed = SecKeyCreateEncryptedData(key, algorithm, payload as CFData, nil) as Data?,
              sealed.count <= sealedLimit else { throw Failure.invalid }
        try Store.coordinate(target.root) {
            try target.checkCurrent()
            let entries = try target.entries()
            guard entries.count < capacity else { throw Failure.full }
            guard !entries.contains(where: { $0.lastPathComponent == target.file(item.id).lastPathComponent })
            else { throw Failure.invalid }
            try Task.checkCancellation()
            try Store.write(sealed, to: target.file(item.id))
        }
    }
}
