import CryptoKit
import Foundation
import Security

struct XauTransferDenial: Error {
    let status: PINStatus
}

enum XauBackupKeychain {
    typealias Service = XauBackupPackage.Service
    typealias Credential = XauBackupPackage.Credential

    /// Scope opaque group locks and protected-content counters without
    /// fetching another environment's Keychain values during a transfer.
    static func tag(_ owner: UUID) -> Data {
        Data(SHA256.hash(data: Data("xauxat.next.transfer-owner.v1/\(owner)".utf8)))
    }

    private static func query(_ service: String, _ account: String?) -> [String: Any] {
        var item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "pt.exsoria.xauxat.next." + service,
            kSecAttrSynchronizable as String: false
        ]
        if let account { item[kSecAttrAccount as String] = account }
        return item
    }

    private static func copy(_ service: String, _ account: String) throws -> (Data, Data?)? {
        var lookup = query(service, account)
        lookup[kSecReturnAttributes as String] = true
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let value = item as? [String: Any],
              let bytes = value[kSecValueData as String] as? Data else { throw XauBackupIssue.unavailable }
        return (bytes, value[kSecAttrGeneric as String] as? Data)
    }

    static func metadata(_ service: Service) throws -> [(String, Data?)] {
        var lookup = query(service.rawValue, nil)
        lookup[kSecReturnAttributes as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitAll
        var item: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &item)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let values = item as? [[String: Any]] else {
            throw XauBackupIssue.unavailable
        }
        return try values.map { entry in
            guard let name = entry[kSecAttrAccount as String] as? String else { throw XauBackupIssue.invalid }
            return (name, entry[kSecAttrGeneric as String] as? Data)
        }
    }

    static func read(_ service: Service, _ account: String) throws -> Credential? {
        guard let (data, marker) = try copy(service.rawValue, account) else { return nil }
        return Credential(service: service, account: account, data: data, marker: marker)
    }

    private static func insert(_ service: String, _ account: String, _ data: Data, marker: Data? = nil) throws {
        var item = query(service, account)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecValueData as String] = data
        if let marker { item[kSecAttrGeneric as String] = marker }
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw XauBackupIssue.unavailable }
    }

    static func restore(_ entries: [Credential], resume: Bool, write: Bool, permit: ProfilePermit) throws {
        for entry in entries {
            try permit.check()
            try Task.checkCancellation()
            if let stored = try read(entry.service, entry.account) {
                guard resume && stored == entry else { throw XauBackupIssue.occupied }
            } else if write {
                try insert(entry.service.rawValue, entry.account, entry.data, marker: entry.marker)
            }
        }
    }

    /// The one receiving installation retains the code through a cold start.
    /// Only after validating the archive and PIN do we bind the import to its
    /// digest. No profile is visible until all files and credentials exist.
    struct Receiver: Codable, Equatable {
        let code: UUID
        var receipt: XauBackupReceipt?
        var throttle: ProfilePINRecord?
    }

    private static let service = "transfer.v1"
    private static let account = "receiver"

    static func receiver() throws -> Receiver? {
        guard let (data, _) = try copy(service, account) else { return nil }
        return try JSONDecoder().decode(Receiver.self, from: data)
    }

    static func enroll() throws -> UUID {
        if let entry = try receiver() { return entry.code }
        let entry = Receiver(code: UUID())
        try insert(service, account, JSONEncoder().encode(entry))
        return entry.code
    }

    static func replace(_ prior: Receiver, with next: Receiver) throws {
        guard prior.code == next.code, prior.receipt == nil || prior.receipt == next.receipt,
              try receiver() == prior else { throw XauBackupIssue.occupied }
        let data = try JSONEncoder().encode(next)
        let status = SecItemUpdate(query(service, account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        guard status == errSecSuccess else { throw XauBackupIssue.unavailable }
    }

    static func retireCode() {
        // This item is only our single-use enrolment secret. Profile keys,
        // journals and both copies of the encrypted archive are untouched.
        _ = SecItemDelete(query(service, account) as CFDictionary)
    }
}
