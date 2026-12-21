import Foundation
import Security
import CryptoKit

/// One storage key per conversation and environment. The caller must persist
/// the three UUIDs separately. No chat name or address enters Keychain metadata.
struct HistoryScope: Sendable {
    let bytes: [UInt8]
    let account: String

    let paired: Bool

    init(environment: UUID, profile: UUID, conversation: UUID, paired: Bool = false) {
        self.paired = paired
        let ids = [environment, profile, conversation].flatMap { id in
            withUnsafeBytes(of: id.uuid) { Array($0) }
        }
        bytes = ids
        account = SHA256.hash(data: Data(ids)).map { String(format: "%02x", $0) }.joined()
    }

    var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: paired ? "pt.exsoria.xauxat.next.paired.v3" : "pt.exsoria.xauxat.next.history.v2",
            kSecAttrAccount as String: account,
            kSecAttrSynchronizable as String: false
        ]
    }

    func directory() throws -> URL {
        let support = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask,
            appropriateFor: nil, create: true
        )
        return support.appendingPathComponent(paired ? "XauPaired" : "XauHistory", isDirectory: true)
            .appendingPathComponent(account, isDirectory: true)
    }

    func prepareDirectory(creating: Bool) throws -> URL {
        let manager = FileManager.default
        var root = try directory()
        if creating && !manager.fileExists(atPath: root.path) {
            try manager.createDirectory(at: root, withIntermediateDirectories: true,
                                        attributes: [.protectionKey: FileProtectionType.complete])
        }
        let info = try root.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard info.isDirectory == true, info.isSymbolicLink == false else {
            throw XauHistory.Failure.unavailable
        }
        try manager.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: root.path)
        var policy = URLResourceValues()
        policy.isExcludedFromBackup = true
        try root.setResourceValues(policy)
        root.removeAllCachedResourceValues()
        guard try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true else {
            throw XauHistory.Failure.unavailable
        }
        return root
    }

    func loadKey() throws -> Data {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        guard status == errSecSuccess, let bytes = item as? Data, bytes.count == Int(XAU_V2_KEY_BYTES) else {
            throw XauHistory.Failure.unavailable
        }
        return bytes
    }

    /// Called only on explicit creation. Never overwrite an existing key.
    func provisionKey() throws -> Data {
        // A crash between Keychain insertion and the initial file commit can
        // leave a pending key. Resume only an explicit create on that key.
        let root = try directory()
        if FileManager.default.fileExists(atPath: root.appendingPathComponent("current").path) {
            throw XauHistory.Failure.exists
        }
        var metadata = query
        metadata[kSecReturnAttributes as String] = true
        var item: CFTypeRef?
        switch SecItemCopyMatching(metadata as CFDictionary, &item) {
        case errSecSuccess:
            guard let record = item as? [String: Any],
                  (record[kSecAttrGeneric as String] as? Data) == Data([0]) else {
                throw XauHistory.Failure.exists
            }
            return try loadKey()
        case errSecItemNotFound:
            guard !FileManager.default.fileExists(atPath: root.path) else {
                throw XauHistory.Failure.unavailable
            }
        default:
            throw XauHistory.Failure.unavailable
        }
        var bytes = Data(count: Int(XAU_V2_KEY_BYTES))
        let status = bytes.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) -> OSStatus in
            guard let base = buffer.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, buffer.count, base)
        }
        guard status == errSecSuccess else { throw XauHistory.Failure.unavailable }
        var entry = query
        entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        entry[kSecAttrGeneric as String] = Data([0])
        entry[kSecValueData as String] = bytes
        let result = SecItemAdd(entry as CFDictionary, nil)
        if result == errSecDuplicateItem { throw XauHistory.Failure.exists }
        guard result == errSecSuccess else { throw XauHistory.Failure.unavailable }
        return bytes
    }

    func finishCreation() throws {
        // Only after Rust authenticated current. A crash may have left the
        // pending marker in place after the initial file was published.
        var metadata = query
        metadata[kSecReturnAttributes as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(metadata as CFDictionary, &item) == errSecSuccess,
              let record = item as? [String: Any],
              let marker = record[kSecAttrGeneric as String] as? Data else {
            throw XauHistory.Failure.refreshRequired
        }
        if marker == Data([1]) { return }
        guard marker == Data([0]) else { throw XauHistory.Failure.refreshRequired }
        let attrs = [kSecAttrGeneric as String: Data([1])]
        guard SecItemUpdate(query as CFDictionary, attrs as CFDictionary) == errSecSuccess else {
            throw XauHistory.Failure.refreshRequired
        }
    }
}
